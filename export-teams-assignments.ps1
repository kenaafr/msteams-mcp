[CmdletBinding()]
param(
    [ValidateSet('active', 'completed', 'all')]
    [string]$StatusFilter = 'active',

    [ValidateRange(1, 100)]
    [int]$Top = 100,

    [string]$OutputDir = (Join-Path $env:USERPROFILE 'TeamsAssignmentExports'),

    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'

trap {
    $message = "Teams exporter failed at line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)`n$($_.InvocationInfo.PositionMessage)"
    Write-Error $message
    break
}

function Resolve-NodeDirectory {
    $nodeCommand = Get-Command node.exe -ErrorAction SilentlyContinue
    if ($nodeCommand) {
        return Split-Path -Parent $nodeCommand.Source
    }

    $candidates = @(
        (Join-Path $env:ProgramFiles 'nodejs'),
        (Join-Path ${env:ProgramFiles(x86)} 'nodejs'),
        (Join-Path $env:LOCALAPPDATA 'Programs\nodejs'),
        (Join-Path $env:APPDATA 'nvm\current'),
        (Join-Path $env:USERPROFILE 'scoop\apps\nodejs\current')
    )

    if ($env:NVM_HOME) { $candidates += $env:NVM_HOME }
    if ($env:NVM_SYMLINK) { $candidates += $env:NVM_SYMLINK }

    if (Test-Path -LiteralPath (Join-Path $env:APPDATA 'nvm')) {
        $versions = Get-ChildItem -LiteralPath (Join-Path $env:APPDATA 'nvm') -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending
        foreach ($version in $versions) {
            $candidates += $version.FullName
        }
    }

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'node.exe'))) {
            return $candidate
        }
    }

    return $null
}

$nodeDirectory = Resolve-NodeDirectory
if (-not $nodeDirectory) {
    throw 'Node.js was not found. Install Node.js 20+ from https://nodejs.org/ or add node.exe to PATH.'
}
$nodePath = Join-Path $nodeDirectory 'node.exe'
$env:Path = "$nodeDirectory;$env:Path"

$msteamsPath = $null
$msteamsCommand = Get-Command msteams -ErrorAction SilentlyContinue
if ($msteamsCommand) {
    $msteamsPath = $msteamsCommand.Source
}

if (-not $msteamsPath) {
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
            $msteamsPath = $candidate
            break
        }
    }
}

if (-not $msteamsPath) {
    throw 'The msteams CLI was not found. Install it first with: npm install -g msteams-mcp'
}

# Bypass msteams.cmd so pagination URLs containing & are not parsed by cmd.exe.
$msteamsCliPath = $null
if ($msteamsPath -match '\.cmd$') {
    $candidate = Join-Path (Split-Path -Parent $msteamsPath) 'node_modules\msteams-mcp\dist\cli.js'
    if (Test-Path -LiteralPath $candidate) {
        $msteamsCliPath = $candidate
    }
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$OutputDir = (Resolve-Path -LiteralPath $OutputDir).Path

function Invoke-AssignmentsPage {
    param([string]$NextLink)

    $tempError = [System.IO.Path]::GetTempFileName()
    try {
        if ($msteamsCliPath) {
            $command = $nodePath
            $baseArgs = @($msteamsCliPath)
        }
        else {
            $command = $msteamsPath
            $baseArgs = @()
        }

        if ($NextLink) {
            $linkArg = $NextLink
            if (-not $msteamsCliPath) {
                $linkArg = '"' + $NextLink + '"'
            }
            $output = & $command @baseArgs list_assignments --nextLink $linkArg --json 2>$tempError
        }
        else {
            $output = & $command @baseArgs list_assignments --statusFilter $StatusFilter --top $Top --json 2>$tempError
        }
        $exitCode = $LASTEXITCODE
        $stderr = if (Test-Path -LiteralPath $tempError) { Get-Content -LiteralPath $tempError -Raw } else { '' }
    }
    finally {
        Remove-Item -LiteralPath $tempError -Force -ErrorAction SilentlyContinue
    }

    if ($exitCode -ne 0) {
        $details = $stderr
        if ($details) {
            $details = $details.Trim()
        }
        if ($details) {
            throw "msteams list_assignments failed with exit code $exitCode.`n$details"
        }
        throw "msteams list_assignments failed with exit code $exitCode."
    }

    $text = ($output -join [Environment]::NewLine)
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw 'msteams returned no JSON output.'
    }

    try {
        $response = $text | ConvertFrom-Json
    }
    catch {
        throw "Could not parse msteams JSON output: $($_.Exception.Message)"
    }

    if ($null -eq $response) {
        throw 'msteams returned a null JSON response.'
    }

    if ($response.success -ne $true) {
        $message = if ($response.error) { $response.error } else { 'Unknown Teams API error.' }
        throw "Teams assignments request failed: $message"
    }

    return $response
}

function Get-DueLocalText {
    param($Assignment)

    if ($null -eq $Assignment.dueDateTime -or [string]::IsNullOrWhiteSpace([string]$Assignment.dueDateTime)) {
        return 'No due date'
    }

    $due = [DateTimeOffset]::Parse([string]$Assignment.dueDateTime)
    if ($null -eq $due) {
        throw "Could not parse due date for assignment $($Assignment.id)."
    }
    return $due.ToLocalTime().ToString('yyyy-MM-dd HH:mm zzz')
}

function Get-DueUtcText {
    param($Assignment)

    if ($null -eq $Assignment.dueDateTime -or [string]::IsNullOrWhiteSpace([string]$Assignment.dueDateTime)) {
        return ''
    }

    $due = [DateTimeOffset]::Parse([string]$Assignment.dueDateTime)
    if ($null -eq $due) {
        throw "Could not parse due date for assignment $($Assignment.id)."
    }
    return $due.ToUniversalTime().ToString('yyyy-MM-dd HH:mm \U\T\C')
}

function Escape-Markdown {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ''
    }

    $clean = $Text -replace '┬á', ' ' -replace '[\r\n]+', ' ' -replace '\s+', ' '
    return ($clean -replace '\|', '\|')
}

$assignments = @()
$seenNextLinks = @{}
$nextLink = $null
$page = 0

do {
    $page++
    if ($page -gt 100) {
        throw 'Stopped after 100 pages to avoid an accidental pagination loop.'
    }

    $response = Invoke-AssignmentsPage -NextLink $nextLink

    if ($null -ne $response.assignments) {
        foreach ($assignment in @($response.assignments)) {
            if ($null -ne $assignment) {
                $assignments += $assignment
            }
        }
    }

    $nextLink = $response.nextLink
    if ($nextLink) {
        if ($seenNextLinks -and $seenNextLinks.ContainsKey([string]$nextLink)) {
            throw 'Teams returned the same continuation link twice; stopped to avoid duplicates.'
        }
        $seenNextLinks[[string]$nextLink] = $true
    }
} while ($nextLink)

$sorted = @($assignments | Sort-Object -Property @{
    Expression = {
        if ($_.dueDateTime) {
            [DateTimeOffset]::Parse([string]$_.dueDateTime)
        }
        else {
            [DateTimeOffset]::MaxValue
        }
    }
})

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$jsonPath = Join-Path $OutputDir "teams-assignments-$timestamp.json"
$markdownPath = Join-Path $OutputDir "teams-assignments-$timestamp.md"

$export = [ordered]@{
    generatedAt = (Get-Date -Format o)
    timeZone = (Get-TimeZone).Id
    statusFilter = $StatusFilter
    count = $sorted.Count
    assignments = @($sorted)
}

$json = $export | ConvertTo-Json -Depth 20

$markdown = @(
    '# Teams Assignments Export'
    ''
    "- Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')"
    "- Status filter: $StatusFilter"
    "- Assignment count: $($sorted.Count)"
    "- Export time zone: $((Get-TimeZone).Id)"
    ''
    '## Due-date summary'
    ''
    '| Due (local) | Due (UTC) | Assignment | Status | Points | Teams |'
    '|---|---|---|---|---:|---|'
)

foreach ($assignment in $sorted) {
    $title = Escape-Markdown ([string]$assignment.displayName)
    $status = Escape-Markdown ([string]$assignment.status)
    $points = if ($null -ne $assignment.maxPoints) { [string]$assignment.maxPoints } else { '' }
    $dueLocal = Get-DueLocalText $assignment
    $dueUtc = Get-DueUtcText $assignment
    $teamsLink = if ($assignment.webUrl) { "[Open in Teams]($($assignment.webUrl))" } else { '' }

    $markdown += "| $dueLocal | $dueUtc | $title | $status | $points | $teamsLink |"
}

$markdown += ''
$markdown += '## Assignment details'
$markdown += ''

foreach ($assignment in $sorted) {
    $title = Escape-Markdown ([string]$assignment.displayName)
    $markdown += "### $title"
    $markdown += ''
    $markdown += "- Due (local): $(Get-DueLocalText $assignment)"
    $markdown += "- Due (UTC): $(Get-DueUtcText $assignment)"
    $markdown += "- Status: $(Escape-Markdown ([string]$assignment.status))"
    if ($null -ne $assignment.maxPoints) {
        $markdown += "- Max points: $($assignment.maxPoints)"
    }
    $markdown += "- Class ID: $($assignment.classId)"
    $markdown += "- Assignment ID: $($assignment.id)"
    if ($assignment.webUrl) {
        $markdown += "- Teams: $($assignment.webUrl)"
    }
    $markdown += ''
}

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllText($jsonPath, $json, $utf8NoBom)
[System.IO.File]::WriteAllText($markdownPath, ($markdown -join [Environment]::NewLine), $utf8NoBom)

Write-Host "Exported $($sorted.Count) assignments."
Write-Host "Markdown: $markdownPath"
Write-Host "JSON:     $jsonPath"

if ($PassThru) {
    return [pscustomobject]@{
        Assignments = @($sorted)
        JsonPath = $jsonPath
        MarkdownPath = $markdownPath
    }
}
