[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

# --- Win32 API for global hotkey ---
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class HotkeyHelper {
    [DllImport("user32.dll")]
    public static extern short GetAsyncKeyState(int vKey);

    public const int VK_CONTROL = 0x11;
    public const int VK_SHIFT   = 0x10;
    public const int VK_F9      = 0x78;

    public static bool IsHotkeyDown() {
        return (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0
            && (GetAsyncKeyState(VK_SHIFT)   & 0x8000) != 0
            && (GetAsyncKeyState(VK_F9)      & 0x8000) != 0;
    }
}
"@

# --- Configuration ---
$script:ConfigPath = Join-Path $PSScriptRoot "ParsecMonitorSwitch.json"
if (-not (Test-Path -Path $script:ConfigPath)) {
    # Fallback: check C:\Scripts (install location)
    $script:ConfigPath = "C:\Scripts\ParsecMonitorSwitch.json"
}

if (-not (Test-Path -Path $script:ConfigPath)) {
    throw "Configuration file not found. Run Install.ps1 first to set up the environment."
}

$jsonConfig = Get-Content -Path $script:ConfigPath -Raw | ConvertFrom-Json

$script:Config = [ordered]@{
    PhysicalMonitorId    = $jsonConfig.PhysicalMonitorId
    MultiMonitorToolPath = $jsonConfig.MultiMonitorToolPath
    ParsecLogDirectory   = Join-Path $env:APPDATA "Parsec"
    ScriptLogFile        = $jsonConfig.ScriptLogFile
    PollSeconds          = 1
}
$script:Config.ParsecLogFile = Join-Path $script:Config.ParsecLogDirectory "log.txt"

# --- State ---
$script:ActiveSessions = New-Object "System.Collections.Generic.HashSet[string]"
$script:LastReadOffset = 0L
$script:PhysicalMonitorState = "unknown"
$script:ParsecWasRunning = $false
$script:LocalOverride = $false
$script:HotkeyWasDown = $false
$script:HotkeyCooldownUntil = $null
$script:SafetyCheckCounter = 0
$script:EventSourceIds = @(
    "ParsecLogChanged",
    "ParsecLogCreated",
    "ParsecLogRenamed"
)

# --- Logging ---
function Write-SwitchLog {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO"
    )

    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[{0}] [{1}] {2}" -f $timestamp, $Level, $Message
    Add-Content -Path $script:Config.ScriptLogFile -Value $line
}

# --- Parsec log parsing ---
function Get-ParsecSessionEvent {
    param(
        [AllowEmptyString()]
        [string]$Line
    )

    if ([string]::IsNullOrWhiteSpace($Line)) {
        return $null
    }

    if ($Line -match "(?i)\b([A-Za-z0-9_]+#\d+)\s+(connected|disconnected)\.") {
        $sessionId = $matches[1].ToUpperInvariant()
        $eventType = $matches[2].ToLowerInvariant()

        if ($sessionId.StartsWith("IPC#")) {
            return $null
        }

        return [PSCustomObject]@{
            SessionId = $sessionId
            EventType = $eventType
        }
    }

    return $null
}

# --- Monitor control ---
function Invoke-MultiMonitorTool {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("enable", "disable")]
        [string]$Action
    )

    if (-not (Test-Path -Path $script:Config.MultiMonitorToolPath)) {
        Write-SwitchLog -Level "ERROR" -Message ("MultiMonitorTool not found: {0}" -f $script:Config.MultiMonitorToolPath)
        return $false
    }

    & $script:Config.MultiMonitorToolPath ("/{0}" -f $Action) $script:Config.PhysicalMonitorId | Out-Null
    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0) {
        Write-SwitchLog -Level "ERROR" -Message ("MultiMonitorTool /{0} failed. ExitCode={1}" -f $Action, $exitCode)
        return $false
    }

    return $true
}

function Set-PhysicalMonitorState {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("enabled", "disabled")]
        [string]$DesiredState,
        [Parameter(Mandatory = $true)]
        [string]$Reason
    )

    if ($script:PhysicalMonitorState -eq $DesiredState) {
        return
    }

    $action = if ($DesiredState -eq "enabled") { "enable" } else { "disable" }
    if (Invoke-MultiMonitorTool -Action $action) {
        $script:PhysicalMonitorState = $DesiredState
        Write-SwitchLog -Message ("Physical monitor {0}. Reason: {1}" -f $DesiredState, $Reason)
    }
}

function Update-MonitorStateFromSessions {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Reason
    )

    # Local override active: keep physical monitor enabled
    if ($script:LocalOverride) {
        Set-PhysicalMonitorState -DesiredState "enabled" -Reason ("{0}; LOCAL OVERRIDE active" -f $Reason)
        return
    }

    if ($script:ActiveSessions.Count -gt 0) {
        Set-PhysicalMonitorState -DesiredState "disabled" -Reason ("{0}; activeSessions={1}" -f $Reason, $script:ActiveSessions.Count)
    }
    else {
        Set-PhysicalMonitorState -DesiredState "enabled" -Reason ("{0}; activeSessions=0" -f $Reason)
    }
}

# --- Hotkey handling ---
function Test-HotkeyToggle {
    $isDown = [HotkeyHelper]::IsHotkeyDown()

    # Cooldown: ignore input for 2 seconds after last toggle
    if ($script:HotkeyCooldownUntil -and (Get-Date) -lt $script:HotkeyCooldownUntil) {
        $script:HotkeyWasDown = $isDown
        return
    }

    if ($isDown -and -not $script:HotkeyWasDown) {
        # Key combo just pressed (edge detection)
        $script:LocalOverride = -not $script:LocalOverride
        $script:HotkeyCooldownUntil = (Get-Date).AddSeconds(2)

        if ($script:LocalOverride) {
            Write-SwitchLog -Message "LOCAL OVERRIDE ON (Ctrl+Shift+F9). Physical monitor forced enabled."
            Set-PhysicalMonitorState -DesiredState "enabled" -Reason "Local override activated by hotkey"
        }
        else {
            Write-SwitchLog -Message "LOCAL OVERRIDE OFF (Ctrl+Shift+F9). Resuming auto-switch."
            Update-MonitorStateFromSessions -Reason "Local override deactivated by hotkey"
        }
    }

    $script:HotkeyWasDown = $isDown
}

# --- Log event processing ---
function Apply-SessionEvent {
    param(
        [AllowEmptyString()]
        [string]$Line
    )

    if ([string]::IsNullOrWhiteSpace($Line)) { return }

    $event = Get-ParsecSessionEvent -Line $Line
    if ($null -eq $event) {
        return
    }

    $changed = $false
    if ($event.EventType -eq "connected") {
        $changed = $script:ActiveSessions.Add($event.SessionId)
        if ($changed) {
            Write-SwitchLog -Message ("Detected connect: {0}" -f $event.SessionId)
        }
    }
    else {
        $changed = $script:ActiveSessions.Remove($event.SessionId)
        if ($changed) {
            Write-SwitchLog -Message ("Detected disconnect: {0}" -f $event.SessionId)
        }
    }

    if ($changed) {
        # Auto-clear override when all sessions disconnect
        if ($script:ActiveSessions.Count -eq 0 -and $script:LocalOverride) {
            $script:LocalOverride = $false
            Write-SwitchLog -Message "LOCAL OVERRIDE auto-cleared (all sessions disconnected)."
        }
        Update-MonitorStateFromSessions -Reason "Parsec log event"
    }
}

function Read-NewLogLines {
    param(
        [switch]$ResetOffset
    )

    if (-not (Test-Path -Path $script:Config.ParsecLogFile)) {
        if ($script:LastReadOffset -ne 0) {
            $script:LastReadOffset = 0
            Write-SwitchLog -Level "WARN" -Message "log.txt missing. Read offset reset."
        }
        return
    }

    $logInfo = Get-Item -Path $script:Config.ParsecLogFile
    if ($ResetOffset -or $logInfo.Length -lt $script:LastReadOffset) {
        $script:LastReadOffset = 0
        Write-SwitchLog -Message "log.txt rotated or truncated. Read offset reset."
    }

    for ($retry = 0; $retry -lt 3; $retry++) {
        $stream = $null
        $reader = $null
        try {
            $stream = [System.IO.FileStream]::new(
                $script:Config.ParsecLogFile,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
            )
            [void]$stream.Seek($script:LastReadOffset, [System.IO.SeekOrigin]::Begin)
            $reader = New-Object System.IO.StreamReader($stream)
            while (($line = $reader.ReadLine()) -ne $null) {
                Apply-SessionEvent -Line $line
            }
            $script:LastReadOffset = $stream.Position
            break
        }
        catch [System.IO.IOException] {
            if ($retry -lt 2) { Start-Sleep -Milliseconds 200 }
        }
        finally {
            if ($reader) { $reader.Dispose() }
            if ($stream) { $stream.Dispose() }
        }
    }
}

# --- Startup: rebuild session state from existing logs ---
function Initialize-SessionStateFromLogs {
    if (-not (Test-Path -Path $script:Config.ParsecLogDirectory)) {
        return
    }

    $script:ActiveSessions.Clear()
    $logFiles = Get-ChildItem -Path $script:Config.ParsecLogDirectory -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match "^log(\.\d+)?\.txt$" } |
        Sort-Object -Property LastWriteTime

    foreach ($logFile in $logFiles) {
        $stream = $null
        $reader = $null
        try {
            $stream = [System.IO.FileStream]::new(
                $logFile.FullName,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
            )
            $reader = New-Object System.IO.StreamReader($stream)
            while (($line = $reader.ReadLine()) -ne $null) {
                $event = Get-ParsecSessionEvent -Line $line
                if ($null -eq $event) { continue }

                if ($event.EventType -eq "connected") {
                    [void]$script:ActiveSessions.Add($event.SessionId)
                }
                else {
                    [void]$script:ActiveSessions.Remove($event.SessionId)
                }
            }
        }
        finally {
            if ($reader) { $reader.Dispose() }
            if ($stream) { $stream.Dispose() }
        }
    }

    if (Test-Path -Path $script:Config.ParsecLogFile) {
        $script:LastReadOffset = (Get-Item -Path $script:Config.ParsecLogFile).Length
    }
    else {
        $script:LastReadOffset = 0
    }
}

# --- Safety: restore monitor if Parsec stops ---
function Apply-SafetyRule {
    $isRunning = @(Get-Process -Name "parsec", "parsecd" -ErrorAction SilentlyContinue).Count -gt 0
    if (-not $isRunning) {
        if ($script:ParsecWasRunning) {
            Write-SwitchLog -Level "WARN" -Message "Parsec process stopped. Forcing physical monitor enable."
        }
        $script:ActiveSessions.Clear()
        if ($script:LocalOverride) {
            $script:LocalOverride = $false
            Write-SwitchLog -Message "LOCAL OVERRIDE auto-cleared (Parsec stopped)."
        }
        Set-PhysicalMonitorState -DesiredState "enabled" -Reason "Parsec process not running"
    }
    $script:ParsecWasRunning = $isRunning
}

# --- FileSystemWatcher setup ---
function Register-LogWatchEvents {
    $watcher = New-Object System.IO.FileSystemWatcher
    $watcher.Path = $script:Config.ParsecLogDirectory
    $watcher.Filter = "*.txt"
    $watcher.IncludeSubdirectories = $false
    $watcher.NotifyFilter = [System.IO.NotifyFilters]"FileName, LastWrite, Size"
    $watcher.EnableRaisingEvents = $true

    Register-ObjectEvent -InputObject $watcher -EventName Changed -SourceIdentifier "ParsecLogChanged" | Out-Null
    Register-ObjectEvent -InputObject $watcher -EventName Created -SourceIdentifier "ParsecLogCreated" | Out-Null
    Register-ObjectEvent -InputObject $watcher -EventName Renamed -SourceIdentifier "ParsecLogRenamed" | Out-Null

    return $watcher
}

# ===== MAIN =====
$watcher = $null
try {
    $scriptDir = Split-Path -Path $script:Config.ScriptLogFile -Parent
    if (-not (Test-Path -Path $scriptDir)) {
        New-Item -Path $scriptDir -ItemType Directory -Force | Out-Null
    }

    if (-not (Test-Path -Path $script:Config.MultiMonitorToolPath)) {
        throw ("MultiMonitorTool not found: {0}" -f $script:Config.MultiMonitorToolPath)
    }
    if (-not (Test-Path -Path $script:Config.ParsecLogDirectory)) {
        throw ("Parsec log directory not found: {0}" -f $script:Config.ParsecLogDirectory)
    }

    Initialize-SessionStateFromLogs
    $script:ParsecWasRunning = @(Get-Process -Name "parsec", "parsecd" -ErrorAction SilentlyContinue).Count -gt 0

    Write-SwitchLog -Message ("Startup complete. ActiveSessions={0}. Hotkey=Ctrl+Shift+F9" -f $script:ActiveSessions.Count)
    Update-MonitorStateFromSessions -Reason "Startup state sync"

    $watcher = Register-LogWatchEvents
    Write-SwitchLog -Message ("Watching {0}" -f $script:Config.ParsecLogFile)

    while ($true) {
        # Check hotkey at ~200ms intervals for responsive detection
        for ($i = 0; $i -lt 5; $i++) {
            Test-HotkeyToggle
            # Non-blocking: drain any pending events
            $evt = Wait-Event -Timeout 0
            if ($null -ne $evt) {
                try {
                    $name = $null
                    $oldName = $null
                    if ($null -ne $evt.SourceEventArgs) {
                        $name = $evt.SourceEventArgs.Name
                        if ($evt.SourceIdentifier -eq "ParsecLogRenamed") {
                            $oldName = $evt.SourceEventArgs.OldName
                        }
                    }

                    if ($evt.SourceIdentifier -eq "ParsecLogRenamed" -and $oldName -ieq "log.txt") {
                        Read-NewLogLines -ResetOffset
                    }
                    elseif ($name -ieq "log.txt") {
                        Read-NewLogLines
                    }
                }
                catch {
                    Write-SwitchLog -Level "ERROR" -Message ("Event handling error: {0}" -f $_.Exception.Message)
                }
                finally {
                    Remove-Event -EventIdentifier $evt.EventIdentifier -ErrorAction SilentlyContinue
                }
            }
            Start-Sleep -Milliseconds 200
        }

        # Safety check every ~30 outer iterations (~30s)
        $script:SafetyCheckCounter++
        if ($script:SafetyCheckCounter -ge 30) {
            $script:SafetyCheckCounter = 0
            Apply-SafetyRule
        }
    }
}
finally {
    try {
        Set-PhysicalMonitorState -DesiredState "enabled" -Reason "Script shutdown"
    }
    catch {}

    foreach ($sourceId in $script:EventSourceIds) {
        Unregister-Event -SourceIdentifier $sourceId -ErrorAction SilentlyContinue
    }
    if ($watcher) {
        $watcher.EnableRaisingEvents = $false
        $watcher.Dispose()
    }

    try {
        Write-SwitchLog -Message "Watcher stopped."
    }
    catch {}
}
