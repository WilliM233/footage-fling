#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Registers the footage-fling scheduled task with idle + manual triggers.

.DESCRIPTION
    Creates a Windows Scheduled Task that runs Move-Recordings.ps1 when
    the PC has been idle for 10 minutes. Also creates config.local.json
    if it doesn't exist, prompting for real paths.

.NOTES
    Must be run as Administrator (elevated).
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$taskName = 'FootageFling'
$scriptPath = Join-Path $PSScriptRoot 'Move-Recordings.ps1'
$localConfigPath = Join-Path $PSScriptRoot 'config.local.json'

# ── Generate config.local.json if missing ────────────────────────────────────

if (-not (Test-Path $localConfigPath)) {
    Write-Host ''
    Write-Host '╔══════════════════════════════════════════════════════════╗' -ForegroundColor Cyan
    Write-Host '║  footage-fling: First-time setup                        ║' -ForegroundColor Cyan
    Write-Host '╚══════════════════════════════════════════════════════════╝' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'No config.local.json found. Let''s create one with your real paths.'
    Write-Host '(This file is gitignored and stays local.)'
    Write-Host ''

    $source = Read-Host 'Source path (where recordings land, e.g. S:\_Recordings)'
    $dest   = Read-Host 'Destination mapped drive path (e.g. V:\_RAW)'
    $unc    = Read-Host 'Destination UNC path (e.g. \\TRUENAS\main-files\VideoProjects\_RAW)'

    $localConfig = @{
        sourcePath     = $source
        destinationPath = $dest
        destinationUNC = $unc
    } | ConvertTo-Json -Depth 2

    $localConfig | Out-File -FilePath $localConfigPath -Encoding utf8
    Write-Host ''
    Write-Host "Created: $localConfigPath" -ForegroundColor Green
    Write-Host ''
}

# ── Check for existing task ──────────────────────────────────────────────────

$existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "Scheduled task '$taskName' already exists. Removing it first..." -ForegroundColor Yellow
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
}

# ── Create the scheduled task ────────────────────────────────────────────────

$action = New-ScheduledTaskAction `
    -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`"" `
    -WorkingDirectory $PSScriptRoot

# Idle trigger: fires when PC idle for 10 minutes
$trigger = New-ScheduledTaskTrigger -Daily -At '12:00AM'

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 4) `
    -MultipleInstances IgnoreNew `
    -RunOnlyIfIdle `
    -IdleDuration (New-TimeSpan -Minutes 10) `
    -IdleWaitTimeout (New-TimeSpan -Hours 24) `
    -RestartOnIdle

Register-ScheduledTask `
    -TaskName $taskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Description 'footage-fling: Moves completed video recordings from local drive to NAS when PC is idle.' `
    -RunLevel Highest |
    Out-Null

Write-Host ''
Write-Host '╔══════════════════════════════════════════════════════════╗' -ForegroundColor Green
Write-Host '║  Scheduled task installed successfully!                  ║' -ForegroundColor Green
Write-Host '╚══════════════════════════════════════════════════════════╝' -ForegroundColor Green
Write-Host ''
Write-Host "  Task name:  $taskName"
Write-Host "  Trigger:    When PC is idle for 10+ minutes"
Write-Host "  Script:     $scriptPath"
Write-Host "  Time limit: 4 hours per run"
Write-Host ''
Write-Host 'You can also run Fling-Now.bat any time to trigger manually.' -ForegroundColor Cyan
Write-Host ''
