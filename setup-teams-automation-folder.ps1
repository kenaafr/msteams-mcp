[CmdletBinding()]
param(
    [string]$SourceDir,

    [string]$TargetDir = 'C:\TeamsAutomation'
)

$ErrorActionPreference = 'Stop'

if (-not $SourceDir) {
    $SourceDir = $PSScriptRoot
    if (-not $SourceDir) {
        $SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    }
}

$files = @(
    'install-teams-assignment-automation.ps1',
    'sync-teams-assignments-to-google-calendar.ps1',
    'export-teams-assignments.ps1',
    'google-oauth.example.json'
)

if (-not (Test-Path -LiteralPath $SourceDir)) {
    throw "Source folder not found: $SourceDir"
}

$missing = @()
foreach ($file in $files) {
    if (-not (Test-Path -LiteralPath (Join-Path $SourceDir $file))) {
        $missing += $file
    }
}

if ($missing.Count -gt 0) {
    throw "These files were not found in ${SourceDir}:`n$($missing -join "`n")"
}

New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null

foreach ($file in $files) {
    Copy-Item -LiteralPath (Join-Path $SourceDir $file) -Destination (Join-Path $TargetDir $file) -Force
}

Write-Host "Teams automation files are ready in: $TargetDir"
Write-Host 'Next: create google-oauth.json in that folder, then run install-teams-assignment-automation.ps1.'
