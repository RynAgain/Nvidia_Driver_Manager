#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Registers a Windows Scheduled Task to run the NVIDIA Driver Manager periodically.
.DESCRIPTION
    Creates a scheduled task that runs Manage-NvidiaDrivers.ps1 at a configurable
    interval (default: every 24 hours). The task runs with SYSTEM privileges to
    ensure silent installation works without user interaction.
.PARAMETER Register
    Register the scheduled task.
.PARAMETER Unregister
    Remove the scheduled task.
.PARAMETER Status
    Show current task status.
.PARAMETER IntervalHours
    Override the check interval from config.json (in hours).
#>

[CmdletBinding()]
param(
    [switch]$Register,
    [switch]$Unregister,
    [switch]$Status,
    [int]$IntervalHours = 0
)

$ErrorActionPreference = "Stop"

$taskName = "NvidiaDriverManager"
$taskDescription = "Automatically checks and installs NVIDIA GPU driver updates for mining rig."
$scriptRoot = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptRoot)) {
    $scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Definition
}

# Load config for interval
$configPath = Join-Path $scriptRoot "config.json"
if (Test-Path $configPath) {
    $config = Get-Content $configPath -Raw | ConvertFrom-Json
    if ($IntervalHours -le 0) {
        $IntervalHours = [int]$config.settings.check_interval_hours
    }
}
if ($IntervalHours -le 0) { $IntervalHours = 24 }

$mainScript = Join-Path $scriptRoot "Manage-NvidiaDrivers.ps1"

# ============================================================================
# FUNCTIONS
# ============================================================================

function Show-TaskStatus {
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue

        # BUG-010 fix: Read actual interval from registered trigger, not config
        $registeredInterval = "Unknown"
        try {
            $rep = $task.Triggers[0].Repetition.Interval
            if ($rep) {
                # Interval is ISO 8601 duration, e.g. "PT24H" or "PT12H"
                if ($rep -match 'PT(\d+)H') {
                    $registeredInterval = "$($Matches[1]) hour(s)"
                }
                elseif ($rep -match 'PT(\d+)M') {
                    $registeredInterval = "$($Matches[1]) minute(s)"
                }
                else {
                    $registeredInterval = $rep
                }
            }
        }
        catch {
            $registeredInterval = "Could not read (config default: $IntervalHours hour(s))"
        }

        Write-Host ""
        Write-Host "  Task Name      : $taskName" -ForegroundColor Cyan
        Write-Host "  State          : $($task.State)" -ForegroundColor $(if ($task.State -eq 'Ready') { 'Green' } else { 'Yellow' })
        Write-Host "  Last Run       : $($info.LastRunTime)" -ForegroundColor White
        Write-Host "  Last Result    : $($info.LastTaskResult)" -ForegroundColor White
        Write-Host "  Next Run       : $($info.NextRunTime)" -ForegroundColor White
        Write-Host "  Interval       : $registeredInterval" -ForegroundColor White
        Write-Host ""
    }
    else {
        Write-Host ""
        Write-Host "  Scheduled task '$taskName' is not registered." -ForegroundColor Yellow
        Write-Host "  Run with -Register to create it." -ForegroundColor Yellow
        Write-Host ""
    }
}

function Register-DriverTask {
    # Remove existing if present
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "[i] Removing existing task '$taskName' before re-registering..." -ForegroundColor Yellow
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }

    if (-not (Test-Path $mainScript)) {
        Write-Host "[x] Main script not found: $mainScript" -ForegroundColor Red
        exit 1
    }

    # Build the action: run PowerShell with the main script
    $action = New-ScheduledTaskAction `
        -Execute "powershell.exe" `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$mainScript`"" `
        -WorkingDirectory $scriptRoot

    # Trigger: repeat at the configured interval, starting now
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours $IntervalHours)

    # Run as SYSTEM with highest privileges
    $principal = New-ScheduledTaskPrincipal `
        -UserId "SYSTEM" `
        -LogonType ServiceAccount `
        -RunLevel Highest

    # Settings: allow running on battery, don't stop on battery, run if missed
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -RestartCount 3 `
        -RestartInterval (New-TimeSpan -Minutes 10) `
        -ExecutionTimeLimit (New-TimeSpan -Hours 2) `
        -MultipleInstances IgnoreNew

    Register-ScheduledTask `
        -TaskName $taskName `
        -Description $taskDescription `
        -Action $action `
        -Trigger $trigger `
        -Principal $principal `
        -Settings $settings `
        -Force | Out-Null

    Write-Host ""
    Write-Host "[+] Scheduled task '$taskName' registered successfully." -ForegroundColor Green
    Write-Host "    Interval : Every $IntervalHours hour(s)" -ForegroundColor White
    Write-Host "    Script   : $mainScript" -ForegroundColor White
    Write-Host "    Run As   : SYSTEM" -ForegroundColor White
    Write-Host ""
}

function Unregister-DriverTask {
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($existing) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-Host ""
        Write-Host "[+] Scheduled task '$taskName' removed successfully." -ForegroundColor Green
        Write-Host ""
    }
    else {
        Write-Host ""
        Write-Host "[i] Scheduled task '$taskName' does not exist. Nothing to remove." -ForegroundColor Yellow
        Write-Host ""
    }
}

# ============================================================================
# MAIN
# ============================================================================

# BUG-013 fix: Removed redundant manual admin check.
# #Requires -RunAsAdministrator already prevents non-admin execution.

if ($Register) {
    Register-DriverTask
}
elseif ($Unregister) {
    Unregister-DriverTask
}
elseif ($Status) {
    Show-TaskStatus
}
else {
    Write-Host ""
    Write-Host "NVIDIA Driver Manager - Scheduled Task Setup" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Usage:" -ForegroundColor White
    Write-Host "  .\Setup-ScheduledTask.ps1 -Register          Create/update the scheduled task" -ForegroundColor White
    Write-Host "  .\Setup-ScheduledTask.ps1 -Unregister        Remove the scheduled task" -ForegroundColor White
    Write-Host "  .\Setup-ScheduledTask.ps1 -Status            Show task status" -ForegroundColor White
    Write-Host "  .\Setup-ScheduledTask.ps1 -Register -IntervalHours 12   Custom interval" -ForegroundColor White
    Write-Host ""
    Show-TaskStatus
}
