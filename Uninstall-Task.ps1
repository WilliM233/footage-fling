#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes the footage-fling scheduled task.
#>

$taskName = 'FootageFling'

$existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    Write-Host "Scheduled task '$taskName' has been removed." -ForegroundColor Green
}
else {
    Write-Host "Scheduled task '$taskName' not found. Nothing to remove." -ForegroundColor Yellow
}
