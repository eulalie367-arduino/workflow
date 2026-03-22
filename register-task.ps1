# register-task.ps1
# Run once as Administrator to schedule the workflow scheduler
# Usage: powershell -ExecutionPolicy Bypass -File register-task.ps1

$TaskName = "ClaudeWorkflowScheduler"
$GitBash = "C:\Program Files\Git\bin\bash.exe"
$Script = "C:\Users\patrick\workflow\scheduler.sh"
$LogFile = "C:\Users\patrick\workflow\logs\task-scheduler.log"

$Action = New-ScheduledTaskAction `
  -Execute $GitBash `
  -Argument "-c `"$Script >> $LogFile 2>&1`""

# run every 10 minutes
$Trigger = New-ScheduledTaskTrigger -RepetitionInterval (New-TimeSpan -Minutes 10) -Once -At (Get-Date)

$Settings = New-ScheduledTaskSettingsSet `
  -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
  -MultipleInstances IgnoreNew `
  -StartWhenAvailable

Register-ScheduledTask `
  -TaskName $TaskName `
  -Action $Action `
  -Trigger $Trigger `
  -Settings $Settings `
  -RunLevel Highest `
  -Force

Write-Host "Task '$TaskName' registered. Runs every 10 minutes."
Write-Host "To run now: Start-ScheduledTask -TaskName '$TaskName'"
Write-Host "To remove:  Unregister-ScheduledTask -TaskName '$TaskName'"
