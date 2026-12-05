[CmdletBinding()]
param(
    [string]$TaskName = 'Teams Assignments to Google Calendar',

    [ValidateSet('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday')]
    [string]$DayOfWeek = 'Monday',

    [ValidatePattern('^([01]\d|2[0-3]):[0-5]\d$')]
    [string]$At = '08:00',

    [ValidateSet('active', 'completed', 'all')]
    [string]$StatusFilter = 'active',

    [string]$TimeZone = 'Europe/London',

    [string]$GoogleOAuthJsonPath,

    [bool]$RunInitialSync = $true
)

$ErrorActionPreference = 'Stop'

function Resolve-MsteamsPath {
    $command = Get-Command msteams -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    $candidates = @()
    if ($env:APPDATA) {
        $candidates += Join-Path $env:APPDATA 'npm\msteams.cmd'
    }

    $npmCommand = Get-Command npm -ErrorAction SilentlyContinue
    if ($npmCommand) {
        try {
            $npmPrefix = (& $npmCommand.Source prefix -g 2>$null | Select-Object -First 1)
            if ($npmPrefix) {
                $candidates += Join-Path $npmPrefix 'msteams.cmd'
                $candidates += Join-Path $npmPrefix 'msteams'
            }
        }
        catch {
            # Fall through to the direct APPDATA candidate above.
        }
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    return $null
}

$installDir = Join-Path $env:LOCALAPPDATA 'TeamsAssignmentAutomation'
$exportSource = Join-Path $PSScriptRoot 'export-teams-assignments.ps1'
$syncSource = Join-Path $PSScriptRoot 'sync-teams-assignments-to-google-calendar.ps1'
$exampleSource = Join-Path $PSScriptRoot 'google-oauth.example.json'

if (-not (Test-Path -LiteralPath $exportSource)) {
    throw "Missing $exportSource. Keep all automation scripts in the same folder."
}
if (-not (Test-Path -LiteralPath $syncSource)) {
    throw "Missing $syncSource. Keep all automation scripts in the same folder."
}
$msteamsPath = Resolve-MsteamsPath
if (-not $msteamsPath) {
    throw 'The msteams CLI was not found. Run: npm install -g msteams-mcp'
}
$env:Path = "$(Split-Path -Parent $msteamsPath);$env:Path"

New-Item -ItemType Directory -Path $installDir -Force | Out-Null
$exportDestination = Join-Path $installDir 'export-teams-assignments.ps1'
$syncDestination = Join-Path $installDir 'sync-teams-assignments-to-google-calendar.ps1'
$configDestination = Join-Path $installDir 'google-oauth.json'

Copy-Item -LiteralPath $exportSource -Destination $exportDestination -Force
Copy-Item -LiteralPath $syncSource -Destination $syncDestination -Force

if ($GoogleOAuthJsonPath) {
    $oauthSource = (Resolve-Path -LiteralPath $GoogleOAuthJsonPath).Path
}
elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'google-oauth.json')) {
    $oauthSource = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'google-oauth.json')).Path
}
else {
    $oauthSource = $null
}

if ($oauthSource) {
    Copy-Item -LiteralPath $oauthSource -Destination $configDestination -Force
    try {
        $config = Get-Content -LiteralPath $configDestination -Raw | ConvertFrom-Json
        $clientId = $config.clientId
        $clientSecret = $config.clientSecret
        if ($config.installed) {
            $clientId = $config.installed.client_id
            $clientSecret = $config.installed.client_secret
        }
        elseif ($config.client_id) {
            $clientId = $config.client_id
            $clientSecret = $config.client_secret
        }
        if ([string]::IsNullOrWhiteSpace($clientId) -or [string]::IsNullOrWhiteSpace($clientSecret)) {
            throw 'clientId and clientSecret (or installed.client_id and installed.client_secret) are required.'
        }
        if ($clientId -match 'YOUR_|REPLACE_' -or $clientSecret -match 'YOUR_|REPLACE_') {
            throw 'Replace the example values with your real Google OAuth TVs and Limited Input devices credentials.'
        }
    }
    catch {
        throw "Invalid Google OAuth config at ${configDestination}: $($_.Exception.Message)"
    }
}
else {
    if (Test-Path -LiteralPath $exampleSource) {
        Copy-Item -LiteralPath $exampleSource -Destination (Join-Path $installDir 'google-oauth.example.json') -Force
    }
    Write-Warning "Google OAuth is not configured yet. Scripts were installed to $installDir."
    Write-Warning "Create a Google OAuth client of type TVs and Limited Input devices, copy google-oauth.example.json to google-oauth.json, fill it in, then rerun this installer."
    return
}

$requiredCommands = @('New-ScheduledTaskAction', 'New-ScheduledTaskTrigger', 'New-ScheduledTaskPrincipal', 'New-ScheduledTaskSettingsSet', 'Register-ScheduledTask')
foreach ($command in $requiredCommands) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Task Scheduler cmdlet $command is unavailable. Use Task Scheduler manually or run this from Windows PowerShell 5.1."
    }
}

$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument (
    "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$syncDestination`" -StatusFilter `"$StatusFilter`" -TimeZone `"$TimeZone`""
)
$trigger = New-ScheduledTaskTrigger -Weekly -WeeksInterval 1 -DaysOfWeek $DayOfWeek -At (
    [datetime]::ParseExact($At, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture)
)
$userId = "$env:USERDOMAIN\$env:USERNAME"
$principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)

try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Exports Teams assignments and syncs due dates to Google Calendar.' -Force | Out-Null
}
catch {
    throw "Could not create the scheduled task automatically: $($_.Exception.Message)`nCreate it manually in Task Scheduler using the command shown below."
}

Write-Host "Installed to: $installDir"
Write-Host "Scheduled task: $TaskName"
Write-Host "Schedule: every $DayOfWeek at $At"
Write-Host "Manual task command:"
Write-Host "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$syncDestination`""

if ($RunInitialSync) {
    Write-Host 'Running the initial sync now. A browser may open for Google sign-in.'
    & $syncDestination -StatusFilter $StatusFilter -TimeZone $TimeZone
    if ($LASTEXITCODE -ne 0) {
        throw "Initial sync failed with exit code $LASTEXITCODE. Check $installDir\sync.log."
    }
}
