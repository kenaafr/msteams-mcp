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

    [switch]$DryRun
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
        throw "Google OAuth config not found at $ConfigPath. Copy google-oauth.example.json to google-oauth.json and fill in your TVs and Limited Input devices client ID and secret."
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

function Start-GoogleDeviceLogin {
    try {
        $device = Invoke-RestMethod -Method Post -Uri 'https://oauth2.googleapis.com/device/code' -Body @{
            client_id = $googleConfig.clientId
            scope = $CalendarScope
        } -ContentType 'application/x-www-form-urlencoded'
    }
    catch {
        throw "Google device authorization failed: $(Get-ErrorMessage $_). If this is 401 invalid_client, create an OAuth client of type 'TVs and Limited Input devices'."
    }

    Write-Log "Google sign-in required. Open $($device.verification_url) and enter code $($device.user_code)."
    if (-not $NoBrowser) {
        try {
            Start-Process $device.verification_url | Out-Null
        }
        catch {
            Write-Log "Could not open the browser automatically; use the URL and code above."
        }
    }

    $deadline = (Get-Date).AddSeconds([int]$device.expires_in)
    $interval = [int]$device.interval
    if ($interval -lt 1) { $interval = 5 }

    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds $interval
        try {
            $token = Invoke-GoogleTokenRequest @{
                client_id = $googleConfig.clientId
                client_secret = $googleConfig.clientSecret
                device_code = $device.device_code
                grant_type = 'urn:ietf:params:oauth:grant-type:device_code'
            }
            $token | Add-Member -NotePropertyName expiry -NotePropertyValue ([DateTimeOffset]::UtcNow.AddSeconds([int]$token.expires_in).ToString('o')) -Force
            return $token
        }
        catch {
            $message = Get-ErrorMessage $_
            if ($message -match 'authorization_pending') {
                continue
            }
            if ($message -match 'slow_down') {
                $interval += 5
                continue
            }
            throw "Google sign-in failed: $message"
        }
    }

    throw 'Google sign-in timed out before authorization completed.'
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

    $token = Start-GoogleDeviceLogin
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
    Write-Log "Starting Teams assignment sync (status=$StatusFilter, dryRun=$DryRun)."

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
            $action = if ($existing) { 'UPDATE' } else { 'CREATE' }
            Write-Log "DRY RUN: $action '$($assignment.displayName)' due $($assignment.dueDateTime)."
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
                    throw
                }
                $eventPath = "/calendars/primary/events/$([uri]::EscapeDataString([string]$existing.id))"
                Invoke-GoogleCalendarRequest -Method Patch -Path $eventPath -Body $body -AccessToken $accessToken | Out-Null
                $updated++
                Write-Log "UPDATED after ID collision: $($assignment.displayName)"
            }
        }
    }

    Write-Log "Sync complete. Created=$created Updated=$updated Skipped=$skipped."
}
catch {
    Write-Log "ERROR: $(Get-ErrorMessage $_)"
    throw
}
