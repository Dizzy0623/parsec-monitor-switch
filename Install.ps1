#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Parsec Monitor Switch - Setup Script
.DESCRIPTION
    Downloads MultiMonitorTool, detects physical monitors, generates config,
    copies the main script, and registers a logon task.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$ScriptDir        = "C:\Scripts"
$ToolDir           = "C:\Tools\MultiMonitorTool"
$MultiMonitorExe   = Join-Path $ToolDir "MultiMonitorTool.exe"
$ConfigPath        = Join-Path $ScriptDir "ParsecMonitorSwitch.json"
$MainScriptDest    = Join-Path $ScriptDir "ParsecMonitorSwitch.ps1"
$LogFile           = Join-Path $ScriptDir "ParsecMonitorSwitch.log"
$TaskName          = "ParsecMonitorSwitch"
$DownloadUrl       = "https://www.nirsoft.net/utils/multimonitortool-x64.zip"

# --- Helper ---
function Write-Step {
    param([string]$Message)
    Write-Host "`n>> $Message" -ForegroundColor Cyan
}

# --- 1. MultiMonitorTool ---
Write-Step "MultiMonitorTool setup"

if (Test-Path -Path $MultiMonitorExe) {
    Write-Host "  Already installed: $MultiMonitorExe"
}
else {
    Write-Host "  Downloading from $DownloadUrl ..."
    if (-not (Test-Path -Path $ToolDir)) {
        New-Item -Path $ToolDir -ItemType Directory -Force | Out-Null
    }

    $zipPath = Join-Path $env:TEMP "multimonitortool-x64.zip"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $DownloadUrl -OutFile $zipPath -UseBasicParsing
    }
    catch {
        Write-Host "  Auto-download failed: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "  Please download MultiMonitorTool manually from:" -ForegroundColor Yellow
        Write-Host "    https://www.nirsoft.net/utils/multi_monitor_tool.html" -ForegroundColor Yellow
        Write-Host "  Extract to: $ToolDir" -ForegroundColor Yellow
        Read-Host "  Press Enter after placing MultiMonitorTool.exe in $ToolDir"
        if (-not (Test-Path -Path $MultiMonitorExe)) {
            throw "MultiMonitorTool.exe not found at $MultiMonitorExe"
        }
    }

    if (Test-Path -Path $zipPath) {
        Write-Host "  Extracting ..."
        Expand-Archive -Path $zipPath -DestinationPath $ToolDir -Force
        Remove-Item -Path $zipPath -Force
    }

    if (-not (Test-Path -Path $MultiMonitorExe)) {
        throw "MultiMonitorTool.exe not found after extraction at $MultiMonitorExe"
    }
    Write-Host "  Installed: $MultiMonitorExe"
}

# --- 2. Detect physical monitors ---
Write-Step "Detecting monitors"

$csvPath = Join-Path $env:TEMP "monitors.csv"
& $MultiMonitorExe /scomma $csvPath
Start-Sleep -Seconds 1

if (-not (Test-Path -Path $csvPath)) {
    throw "Failed to export monitor list. Ensure monitors are connected."
}

$monitors = Import-Csv -Path $csvPath
Remove-Item -Path $csvPath -Force

# Filter out Parsec VDA (Short Monitor ID = PSCCDD0) and inactive monitors
$physicalMonitors = @($monitors | Where-Object {
    $_."Short Monitor ID" -ne "PSCCDD0" -and $_."Active" -eq "Yes"
})

if ($physicalMonitors.Count -eq 0) {
    # Fallback: include inactive monitors too (physical monitor may be disabled)
    $physicalMonitors = @($monitors | Where-Object {
        $_."Short Monitor ID" -ne "PSCCDD0"
    })
}

if ($physicalMonitors.Count -eq 0) {
    throw "No physical monitors detected. Only Parsec VDA was found."
}

Write-Host ""
Write-Host "  Physical monitors found:" -ForegroundColor Green

$selectedMonitor = $null
if ($physicalMonitors.Count -eq 1) {
    $m = $physicalMonitors[0]
    Write-Host ("    {0} - {1} ({2})" -f $m."Monitor ID", $m."Name", $m."Resolution")
    $selectedMonitor = $m
    Write-Host "  Auto-selected (only one physical monitor)."
}
else {
    for ($i = 0; $i -lt $physicalMonitors.Count; $i++) {
        $m = $physicalMonitors[$i]
        Write-Host ("    [{0}] {1} - {2} ({3})" -f ($i + 1), $m."Monitor ID", $m."Name", $m."Resolution")
    }

    do {
        $choice = Read-Host "`n  Select monitor number [1-$($physicalMonitors.Count)]"
        $choiceNum = 0
        $valid = [int]::TryParse($choice, [ref]$choiceNum) -and $choiceNum -ge 1 -and $choiceNum -le $physicalMonitors.Count
        if (-not $valid) {
            Write-Host "  Invalid selection. Please enter a number between 1 and $($physicalMonitors.Count)." -ForegroundColor Yellow
        }
    } while (-not $valid)

    $selectedMonitor = $physicalMonitors[$choiceNum - 1]
}

$physicalMonitorId = $selectedMonitor."Monitor ID"
Write-Host "`n  Selected: $physicalMonitorId" -ForegroundColor Green

# --- 3. Generate config JSON ---
Write-Step "Generating configuration"

if (-not (Test-Path -Path $ScriptDir)) {
    New-Item -Path $ScriptDir -ItemType Directory -Force | Out-Null
}

$config = [ordered]@{
    PhysicalMonitorId    = $physicalMonitorId
    MultiMonitorToolPath = $MultiMonitorExe
    ScriptLogFile        = $LogFile
}
$config | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8

Write-Host "  Config saved: $ConfigPath"

# --- 4. Copy main script ---
Write-Step "Installing main script"

$sourceScript = Join-Path $PSScriptRoot "ParsecMonitorSwitch.ps1"
if (-not (Test-Path -Path $sourceScript)) {
    throw "ParsecMonitorSwitch.ps1 not found in $PSScriptRoot. Run Install.ps1 from the repository directory."
}

Copy-Item -Path $sourceScript -Destination $MainScriptDest -Force
Write-Host "  Copied to: $MainScriptDest"

# --- 5. Register scheduled task ---
Write-Step "Registering scheduled task"

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existingTask) {
    Write-Host "  Task '$TaskName' already exists. Replacing..."
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

$action = New-ScheduledTaskAction `
    -Execute "powershell.exe" `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$MainScriptDest`""

$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME

$principal = New-ScheduledTaskPrincipal `
    -UserId $env:USERNAME `
    -RunLevel Highest `
    -LogonType Interactive

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 `
    -RestartInterval ([TimeSpan]::FromMinutes(1))

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Principal $principal `
    -Settings $settings `
    -Description "Parsec Monitor Auto-Switch: disables physical monitor during remote sessions" | Out-Null

Write-Host "  Task '$TaskName' registered (logon trigger, highest privileges)."

# --- Done ---
Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Installation complete!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Config:   $ConfigPath"
Write-Host "  Script:   $MainScriptDest"
Write-Host "  Log:      $LogFile"
Write-Host "  Hotkey:   Ctrl+Shift+F9 (toggle local override)"
Write-Host ""
Write-Host "  The script will start automatically at next logon."
Write-Host "  To start now: Start-ScheduledTask -TaskName '$TaskName'"
Write-Host ""
