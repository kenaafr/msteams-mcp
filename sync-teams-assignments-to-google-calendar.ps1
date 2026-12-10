[CmdletBinding()]
param(
    [ValidateSet('active', 'completed', 'all')]
    [string]$StatusFilter = 'active',

    [ValidateRange(1, 100)]
    [int]$Top = 100,

    [string]$OutputDir = (Join-Path $env:USERPROFILE 'TeamsAssignmentExports'),

    [string]$ConfigPath,

    [string]$TokenPath = (Join-Path $env:LOCALAPPDATA 'TeamsAssignmentAutomation\google-token.bin'),

    [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'TeamsAssignmentAutomation\sync.log'),

    [string]$TimeZone = 'Europe/London',

    [switch]$NoBrowser,

    [switch]$DryRun,

    [switch]$OnlyNew
)

$scriptRoot = $PSScriptRoot
if (-not $scriptRoot) {
    $scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $scriptRoot 'google-oauth.json'
}

$ErrorActionPreference = 'Stop'
$CalendarScope = 'https://www.googleapis.com/auth/calendar.events'

try {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData -ErrorAction Stop
}
catch {
    # PowerShell 7 on Windows normally exposes this assembly already.
}

function Write-Log {
    param([string]$Message)

    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    Write-Host $line
}

function Get-ErrorMessage {
    param($ErrorRecord)

    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) {
        return $ErrorRecord.ErrorDetails.Message
    }
    return $ErrorRecord.Exception.Message
}

function Get-GoogleOAuthConfig {
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "Google OAuth config not found at $ConfigPath. Copy google-oauth.example.json to google-oauth.json and fill in your Desktop app client ID and secret."
    }

    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $clientId = $config.clientId
    $clientSecret = $config.clientSecret

    # Accept Google's native OAuth client JSON formats directly.
    if ($config.installed) {
        $clientId = $config.installed.client_id
        $clientSecret = $config.installed.client_secret
    }
    elseif ($config.client_id) {
        $clientId = $config.client_id
        $clientSecret = $config.client_secret
    }

    if ([string]::IsNullOrWhiteSpace($clientId)) {
        throw "google-oauth.json is missing clientId (or installed.client_id)."
    }
    if ([string]::IsNullOrWhiteSpace($clientSecret)) {
        throw "google-oauth.json is missing clientSecret (or installed.client_secret)."
    }

    return [pscustomobject]@{
        clientId = $clientId
        clientSecret = $clientSecret
    }
}

function ConvertTo-ProtectedBytes {
    param([string]$Text)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $entropy = [System.Text.Encoding]::UTF8.GetBytes('TeamsAssignmentAutomation.GoogleToken.v1')
    return [System.Security.Cryptography.ProtectedData]::Protect(
        $bytes,
        $entropy,
        [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
}

function ConvertFrom-ProtectedBytes {
    param([byte[]]$Data)

    $entropy = [System.Text.Encoding]::UTF8.GetBytes('TeamsAssignmentAutomation.GoogleToken.v1')
    $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $Data,
        $entropy,
        [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Read-GoogleToken {
    if (-not (Test-Path -LiteralPath $TokenPath)) {
        return $null
    }

    $protected = [System.IO.File]::ReadAllBytes($TokenPath)
    $json = ConvertFrom-ProtectedBytes $protected
    return $json | ConvertFrom-Json
}

function Save-GoogleToken {
    param($Token)

    $json = $Token | ConvertTo-Json -Depth 10
    $protected = ConvertTo-ProtectedBytes $json
    [System.IO.File]::WriteAllBytes($TokenPath, $protected)
}

function Invoke-GoogleTokenRequest {
    param([hashtable]$Body)

    try {
        return Invoke-RestMethod -Method Post -Uri 'https://oauth2.googleapis.com/token' -Body $Body -ContentType 'application/x-www-form-urlencoded'
    }
    catch {
        throw "Google token request failed: $(Get-ErrorMessage $_)"
    }
}

function Start-GoogleLoopbackLogin {
    $portFinder = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $portFinder.Start()
    $port = ([System.Net.IPEndPoint]$portFinder.LocalEndpoint).Port
    $portFinder.Stop()

    $redirectUri = "http://127.0.0.1:$port/callback"
    $authorizeParams = [ordered]@{
        client_id = $googleConfig.clientId
        redirect_uri = $redirectUri
        response_type = 'code'
        scope = $CalendarScope
        access_type = 'offline'
        prompt = 'consent'
    }
    $pairs = foreach ($entry in $authorizeParams.GetEnumerator()) {
        '{0}={1}' -f $entry.Key, [uri]::EscapeDataString([string]$entry.Value)
    }
    $authUrl = 'https://accounts.google.com/o/oauth2/v2/auth?' + ($pairs -join '&')

    Write-Log "Google sign-in required. If a browser does not open, visit: $authUrl"
    if (-not $NoBrowser) {
        try {
            Start-Process $authUrl | Out-Null
        }
        catch {
            Write-Log "Could not open the browser automatically; use the URL above."
        }
    }

    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $port)
    $callback = @{}
    $listener.Start()
    try {
        $acceptTask = $listener.AcceptTcpClientAsync()
        if (-not $acceptTask.Wait([TimeSpan]::FromMinutes(5))) {
            throw 'Google sign-in timed out waiting for the browser callback.'
        }

        $client = $acceptTask.Result
        try {
            $stream = $client.GetStream()
            $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 1024, $true)
            $requestLine = $reader.ReadLine()
            $requestParts = $requestLine -split ' '
            if ($requestParts.Count -lt 2) {
                throw 'Invalid OAuth callback request.'
            }

            $requestUri = [uri]("http://127.0.0.1:$port" + $requestParts[1])
            foreach ($pair in ($requestUri.Query.TrimStart('?') -split '&')) {
                if (-not $pair) { continue }
                $keyValue = $pair -split '=', 2
                $key = [uri]::UnescapeDataString($keyValue[0])
                $value = ''
                if ($keyValue.Count -gt 1) {
                    $value = [uri]::UnescapeDataString($keyValue[1])
                }
                $callback[$key] = $value
            }

            if ($callback['error']) {
                $html = '<html><body><h2>Authorization failed</h2><p>You can close this window and return to PowerShell.</p></body></html>'
            }
            else {
                $html = '<html><body><h2>Authorization successful</h2><p>You can close this window and return to PowerShell.</p></body></html>'
            }

            $response = "HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nConnection: close`r`nContent-Length: $([System.Text.Encoding]::UTF8.GetByteCount($html))`r`n`r`n$html"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($response)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        }
        finally {
            $client.Close()
        }
    }
    finally {
        $listener.Stop()
    }

    if ($callback['error']) {
        throw "Google authorization failed: $($callback['error'])"
    }
    if (-not $callback['code']) {
        throw 'Google authorization did not return a code.'
    }

    $token = Invoke-GoogleTokenRequest @{
        client_id = $googleConfig.clientId
        client_secret = $googleConfig.clientSecret
        code = $callback['code']
        grant_type = 'authorization_code'
        redirect_uri = $redirectUri
    }
    $token | Add-Member -NotePropertyName expiry -NotePropertyValue ([DateTimeOffset]::UtcNow.AddSeconds([int]$token.expires_in).ToString('o')) -Force
    return $token
}

function Get-GoogleAccessToken {
    $cached = Read-GoogleToken
    if ($cached -and $cached.access_token -and $cached.expiry) {
        $expiry = [DateTimeOffset]::Parse([string]$cached.expiry)
        if ($expiry -gt [DateTimeOffset]::UtcNow.AddMinutes(5)) {
            return $cached.access_token
        }
    }

    if ($cached -and $cached.refresh_token) {
        $refreshed = Invoke-GoogleTokenRequest @{
            client_id = $googleConfig.clientId
            client_secret = $googleConfig.clientSecret
            refresh_token = $cached.refresh_token
            grant_type = 'refresh_token'
        }
        if (-not $refreshed.refresh_token) {
            $refreshed | Add-Member -NotePropertyName refresh_token -NotePropertyValue $cached.refresh_token -Force
        }
        $refreshed | Add-Member -NotePropertyName expiry -NotePropertyValue ([DateTimeOffset]::UtcNow.AddSeconds([int]$refreshed.expires_in).ToString('o')) -Force
        Save-GoogleToken $refreshed
        return $refreshed.access_token
    }

    $token = Start-GoogleLoopbackLogin
    Save-GoogleToken $token
    return $token.access_token
}

function Invoke-GoogleCalendarRequest {
    param(
        [string]$Method,
        [string]$Path,
        [object]$Body,
        [string]$AccessToken
    )

    $parameters = @{
        Method = $Method
        Uri = "https://www.googleapis.com/calendar/v3$Path"
        Headers = @{ Authorization = "Bearer $AccessToken" }
        ContentType = 'application/json; charset=utf-8'
    }
    if ($null -ne $Body) {
        $parameters.Body = $Body | ConvertTo-Json -Depth 20 -Compress
    }

    try {
        return Invoke-RestMethod @parameters
    }
    catch {
        throw "Google Calendar API $Method $Path failed: $(Get-ErrorMessage $_)"
    }
}

function Get-ExistingAssignmentEvent {
    param($Assignment, [string]$AccessToken)

    $property = [uri]::EscapeDataString("teamsAssignmentId=$($Assignment.id)")
    $path = "/calendars/primary/events?privateExtendedProperty=$property&maxResults=10&singleEvents=true"
    $result = Invoke-GoogleCalendarRequest -Method Get -Path $path -AccessToken $AccessToken
    $items = @($result.items | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) {
        return $null
    }
    if ($items.Count -gt 1) {
        Write-Log "WARNING: Found $($items.Count) calendar events for assignment $($Assignment.id); updating the first."
    }
    return $items[0]
}

function New-AssignmentEventBody {
    param($Assignment)

    $due = [DateTimeOffset]::Parse([string]$Assignment.dueDateTime)
    $title = ([string]$Assignment.displayName) -replace '┬á', ' ' -replace '\s+', ' '
    $description = @(
        'Microsoft Teams assignment deadline.',
        "Due: $($due.ToString('yyyy-MM-dd HH:mm zzz'))",
        "Status: $($Assignment.status)",
        "Class ID: $($Assignment.classId)",
        "Assignment ID: $($Assignment.id)",
        "Open in Teams: $($Assignment.webUrl)",
        '',
        'Created automatically by Teams Assignment Automation.'
    ) -join "`n"

    return [ordered]@{
        summary = "DUE: $title"
        description = $description
        start = @{
            dateTime = $due.ToString('yyyy-MM-ddTHH:mm:sszzz')
            timeZone = $TimeZone
        }
        end = @{
            dateTime = $due.AddMinutes(15).ToString('yyyy-MM-ddTHH:mm:sszzz')
            timeZone = $TimeZone
        }
        transparency = 'transparent'
        visibility = 'private'
        reminders = @{ useDefault = $true }
        extendedProperties = @{
            private = @{
                teamsAssignmentId = $Assignment.id
                teamsClassId = $Assignment.classId
                teamsDueDateTime = $Assignment.dueDateTime
                teamsSource = 'teams-assignments'
            }
        }
    }
}

New-Item -ItemType Directory -Path (Split-Path -Parent $TokenPath) -Force | Out-Null
New-Item -ItemType Directory -Path (Split-Path -Parent $LogPath) -Force | Out-Null
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

try {
    Write-Log "Starting Teams assignment sync (status=$StatusFilter, dryRun=$DryRun, onlyNew=$OnlyNew)."

    $exportScript = Join-Path $scriptRoot 'export-teams-assignments.ps1'
    if (-not (Test-Path -LiteralPath $exportScript)) {
        throw "Exporter script not found at $exportScript."
    }

    $exportResult = & $exportScript -StatusFilter $StatusFilter -Top $Top -OutputDir $OutputDir -PassThru
    $assignments = @($exportResult.Assignments)
    Write-Log "Exported $($assignments.Count) assignments to $($exportResult.MarkdownPath) and $($exportResult.JsonPath)."

    if ($assignments.Count -eq 0) {
        Write-Log 'No assignments to sync.'
        return
    }

    $googleConfig = Get-GoogleOAuthConfig
    $accessToken = Get-GoogleAccessToken
    $created = 0
    $updated = 0
    $skipped = 0

    foreach ($assignment in $assignments) {
        if (-not $assignment.dueDateTime) {
            Write-Log "SKIP: '$($assignment.displayName)' has no due date."
            $skipped++
            continue
        }

        $existing = Get-ExistingAssignmentEvent -Assignment $assignment -AccessToken $accessToken
        $body = New-AssignmentEventBody -Assignment $assignment

        if ($DryRun) {
            if ($existing) {
                if ($OnlyNew) { $action = 'SKIP' } else { $action = 'UPDATE' }
            }
            else {
                $action = 'CREATE'
            }
            Write-Log "DRY RUN: $action '$($assignment.displayName)' due $($assignment.dueDateTime)."
            continue
        }

        if ($existing -and $OnlyNew) {
            $skipped++
            Write-Log "SKIP existing: $($assignment.displayName)"
            continue
        }

        if ($existing) {
            $eventPath = "/calendars/primary/events/$([uri]::EscapeDataString([string]$existing.id))"
            Invoke-GoogleCalendarRequest -Method Patch -Path $eventPath -Body $body -AccessToken $accessToken | Out-Null
            $updated++
            Write-Log "UPDATED: $($assignment.displayName)"
        }
        else {
            $body.id = 'teamsassignment' + (([string]$assignment.id) -replace '-', '')
            try {
                Invoke-GoogleCalendarRequest -Method Post -Path '/calendars/primary/events' -Body $body -AccessToken $accessToken | Out-Null
                $created++
                Write-Log "CREATED: $($assignment.displayName)"
            }
            catch {
                $existing = Get-ExistingAssignmentEvent -Assignment $assignment -AccessToken $accessToken
                if (-not $existing) {
                    $deterministicPath = "/calendars/primary/events/$([uri]::EscapeDataString([string]$body.id))"
                    try {
                        $existing = Invoke-GoogleCalendarRequest -Method Get -Path $deterministicPath -AccessToken $accessToken
                    }
                    catch {
                        $existing = $null
                    }
                }
                if (-not $existing) {
                    throw
                }
                $eventPath = "/calendars/primary/events/$([uri]::EscapeDataString([string]$existing.id))"
                Invoke-GoogleCalendarRequest -Method Patch -Path $eventPath -Body $body -AccessToken $accessToken | Out-Null
                $updated++
                Write-Log "UPDATED after duplicate check: $($assignment.displayName)"
            }
        }
    }

    Write-Log "Sync complete. Created=$created Updated=$updated Skipped=$skipped."
}
catch {
    Write-Log "ERROR: $(Get-ErrorMessage $_)`n$($_.InvocationInfo.PositionMessage)`n$($_.ScriptStackTrace)"
    throw
}
