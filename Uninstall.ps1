#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Parsec Monitor Switch - Uninstall Script
.DESCRIPTION
    Removes the scheduled task, script files, config, and optionally MultiMonitorTool.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$ScriptDir      = "C:\Scripts"
$ToolDir        = "C:\Tools\MultiMonitorTool"
$TaskName       = "ParsecMonitorSwitch"

$filesToRemove = @(
    (Join-Path $ScriptDir "ParsecMonitorSwitch.ps1"),
    (Join-Path $ScriptDir "ParsecMonitorSwitch.json"),
    (Join-Path $ScriptDir "ParsecMonitorSwitch.log")
)

function Write-Step {
    param([string]$Message)
    Write-Host "`n>> $Message" -ForegroundColor Cyan
}

# --- 1. Stop running task ---
Write-Step "Stopping running task"

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task -and $task.State -eq "Running") {
    Stop-ScheduledTask -TaskName $TaskName
    Write-Host "  Task stopped."
}
else {
    Write-Host "  Task not running."
}

# --- 2. Remove scheduled task ---
Write-Step "Removing scheduled task"

if ($task) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "  Task '$TaskName' removed."
}
else {
    Write-Host "  Task '$TaskName' not found (already removed)."
}

# --- 3. Remove script files ---
Write-Step "Removing script files"

foreach ($file in $filesToRemove) {
    if (Test-Path -Path $file) {
        Remove-Item -Path $file -Force
        Write-Host "  Removed: $file"
    }
    else {
        Write-Host "  Not found: $file"
    }
}

# --- 4. Remove MultiMonitorTool (with confirmation) ---
Write-Step "MultiMonitorTool cleanup"

if (Test-Path -Path $ToolDir) {
    $answer = Read-Host "  Remove MultiMonitorTool at $ToolDir ? [y/N]"
    if ($answer -ieq "y") {
        Remove-Item -Path $ToolDir -Recurse -Force
        Write-Host "  Removed: $ToolDir"

        # Clean up parent if empty
        $parentDir = Split-Path -Path $ToolDir -Parent
        if ((Test-Path -Path $parentDir) -and @(Get-ChildItem -Path $parentDir).Count -eq 0) {
            Remove-Item -Path $parentDir -Force
            Write-Host "  Removed empty parent: $parentDir"
        }
    }
    else {
        Write-Host "  Kept: $ToolDir"
    }
}
else {
    Write-Host "  MultiMonitorTool not found at $ToolDir (already removed)."
}

# --- Done ---
Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Uninstall complete!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
