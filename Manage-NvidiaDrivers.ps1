#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    NVIDIA Driver Manager - Automatic driver management for multi-GPU mining rigs.
.DESCRIPTION
    Detects all NVIDIA GPUs (GTX 1080 and GTX 1080 Ti), checks for the latest
    drivers, downloads and installs them silently. Designed for Windows 10
    mining rigs with mixed GPU configurations.
.NOTES
    Must be run as Administrator.
    Supports: GTX 1080, GTX 1080 Ti (configurable via config.json)
#>

# BUG-004 fix: Removed explicit [switch]$Verbose -- CmdletBinding provides it.
[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [switch]$Force,
    [switch]$SkipBackup
)

# ============================================================================
# INITIALIZATION
# ============================================================================

$ErrorActionPreference = "Stop"
$scriptRoot = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptRoot)) {
    $scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Definition
}

# Import modules
$modulesPath = Join-Path $scriptRoot "modules"
Import-Module (Join-Path $modulesPath "Get-GpuInfo.psm1") -Force
Import-Module (Join-Path $modulesPath "Install-NvidiaDriver.psm1") -Force

# Load configuration
$configPath = Join-Path $scriptRoot "config.json"
if (-not (Test-Path $configPath)) {
    Write-Error "Configuration file not found: $configPath"
    exit 1
}
$config = Get-Content $configPath -Raw | ConvertFrom-Json

# Setup logging
$logDir = $config.settings.log_path
if (-not [System.IO.Path]::IsPathRooted($logDir)) {
    $logDir = Join-Path $scriptRoot $logDir
}
if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}
$logFile = Join-Path $logDir "nvidia_driver_manager_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"

# BUG-006 fix: Read API URL from config, fall back to default
$apiUrl = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php"
if ($config.nvidia_api -and $config.nvidia_api.driver_lookup_url) {
    $apiUrl = $config.nvidia_api.driver_lookup_url
}

# ============================================================================
# LOGGING FUNCTION
# ============================================================================

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR", "SUCCESS")][string]$Level = "INFO"
    )

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $prefix = switch ($Level) {
        "INFO"    { "[i]" }
        "WARN"    { "[!]" }
        "ERROR"   { "[x]" }
        "SUCCESS" { "[+]" }
    }
    $logEntry = "$timestamp $prefix $Message"

    # Console output with indicators
    switch ($Level) {
        "INFO"    { Write-Host $logEntry -ForegroundColor Cyan }
        "WARN"    { Write-Host $logEntry -ForegroundColor Yellow }
        "ERROR"   { Write-Host $logEntry -ForegroundColor Red }
        "SUCCESS" { Write-Host $logEntry -ForegroundColor Green }
    }

    # File output
    Add-Content -Path $logFile -Value $logEntry -ErrorAction SilentlyContinue
}

# ============================================================================
# MAIN EXECUTION
# ============================================================================

Write-Log "========================================" "INFO"
Write-Log "  NVIDIA Driver Manager v1.0" "INFO"
Write-Log "  Multi-GPU Mining Rig Edition" "INFO"
Write-Log "========================================" "INFO"
Write-Log "Log file: $logFile" "INFO"
Write-Log "" "INFO"

# BUG-013 fix: Removed redundant manual admin check. #Requires -RunAsAdministrator
# already prevents the script from running without admin. Keeping a log line for clarity.
Write-Log "Running with administrator privileges." "INFO"

# --- Step 1: Detect GPUs ---
Write-Log "--- GPU Detection ---" "INFO"

if (-not (Test-NvidiaGpuPresent)) {
    Write-Log "No NVIDIA GPUs detected in the system. Exiting." "ERROR"
    exit 1
}

# BUG-002 fix: Force array context so .Count works even with single GPU
$detectedGpus = @(Get-NvidiaGpuList -Verbose:$VerbosePreference)
Write-Log "Detected $($detectedGpus.Count) NVIDIA GPU(s):" "INFO"

foreach ($gpu in $detectedGpus) {
    Write-Log "  -> $($gpu.Name) | DeviceID: $($gpu.DeviceId) | Driver: $($gpu.NvidiaVersion) | VRAM: $($gpu.AdapterRAM_GB) GB" "INFO"
}

# --- Step 2: Map GPUs to config ---
Write-Log "" "INFO"
Write-Log "--- GPU Configuration Mapping ---" "INFO"

$mappedGpus = @(Get-GpuConfigMapping -GpuList $detectedGpus -Config $config -Verbose:$VerbosePreference)

if ($mappedGpus.Count -eq 0) {
    Write-Log "No detected GPUs match the supported configuration. Check config.json." "ERROR"
    exit 1
}

Write-Log "Mapped $($mappedGpus.Count) GPU(s) to configuration:" "INFO"
foreach ($mgpu in $mappedGpus) {
    Write-Log "  -> $($mgpu.GpuName) (Detected as: $($mgpu.DetectedName)) | Current: $($mgpu.CurrentVersion)" "INFO"
}

# --- Step 3: Check for driver updates (deduplicate by product ID) ---
Write-Log "" "INFO"
Write-Log "--- Driver Update Check ---" "INFO"

# Group GPUs by ProductId to avoid duplicate downloads
# Both 1080 and 1080 Ti may share the same driver package, but have different product IDs
$gpuGroups = $mappedGpus | Group-Object -Property ProductId

$downloadQueue = @()
$allUpToDate = $true
# BUG-009 fix: Track how many API calls succeeded vs attempted
$apiChecksAttempted = 0
$apiChecksSucceeded = 0

foreach ($group in $gpuGroups) {
    $representative = $group.Group[0]
    $gpuNames = ($group.Group | ForEach-Object { $_.GpuName }) -join ", "

    Write-Log "Checking latest driver for: $gpuNames ..." "INFO"
    $apiChecksAttempted++

    # BUG-006 fix: Pass $apiUrl from config instead of relying on hardcoded default
    $latestDriver = Get-LatestNvidiaDriver `
        -ApiUrl $apiUrl `
        -ProductSeriesId $representative.ProductSeriesId `
        -ProductId $representative.ProductId `
        -OsId $representative.OsId `
        -LanguageId $representative.LanguageId `
        -DriverType $config.settings.driver_type `
        -AllowBeta $config.settings.allow_beta_drivers `
        -Verbose:$VerbosePreference

    if (-not $latestDriver.Success) {
        Write-Log "Failed to query latest driver for $gpuNames. Skipping." "WARN"
        continue
    }

    $apiChecksSucceeded++
    Write-Log "Latest available: $($latestDriver.Version) (Released: $($latestDriver.ReleaseDate))" "INFO"

    # Compare with each GPU in the group
    $needsUpdate = $false
    foreach ($gpu in $group.Group) {
        $comparison = Compare-DriverVersion -InstalledVersion $gpu.CurrentVersion -LatestVersion $latestDriver.Version
        Write-Log "  $($gpu.GpuName): $($comparison.Message)" $(if ($comparison.NeedsUpdate) { "WARN" } else { "SUCCESS" })

        if ($comparison.NeedsUpdate) {
            $needsUpdate = $true
            $allUpToDate = $false
        }
    }

    if ($needsUpdate -or $Force) {
        if ($Force -and -not $needsUpdate) {
            Write-Log "  Force flag set - will reinstall even though driver is current." "WARN"
        }

        $downloadQueue += [PSCustomObject]@{
            GpuNames    = $gpuNames
            LatestDriver = $latestDriver
            Representative = $representative
        }
    }
}

# BUG-009 fix: If all API calls failed, don't report "up to date" -- report error
if ($apiChecksAttempted -gt 0 -and $apiChecksSucceeded -eq 0) {
    Write-Log "" "INFO"
    Write-Log "All driver API queries failed ($apiChecksAttempted attempted, 0 succeeded). Cannot determine update status." "ERROR"
    Write-Log "Check network connectivity and verify NVIDIA API endpoint." "ERROR"
    # BUG-014 fix: Run cleanup even on error path
    $downloadPath = $config.settings.driver_download_path
    Remove-OldDriverPackages -DownloadPath $downloadPath -KeepCount 2 -Verbose:$VerbosePreference
    exit 1
}

if ($allUpToDate -and -not $Force) {
    Write-Log "" "INFO"
    Write-Log "All GPU drivers are up to date. No action needed." "SUCCESS"

    if ($CheckOnly) {
        Write-Log "Check-only mode. Exiting." "INFO"
    }

    # BUG-014 fix: Run cleanup on "up to date" exit path too
    $downloadPath = $config.settings.driver_download_path
    Remove-OldDriverPackages -DownloadPath $downloadPath -KeepCount 2 -Verbose:$VerbosePreference
    Write-Log "Old driver packages cleaned up." "INFO"
    exit 0
}

if ($CheckOnly) {
    Write-Log "" "INFO"
    Write-Log "Check-only mode. Updates are available but will not be installed." "WARN"
    Write-Log "Run without -CheckOnly to install updates." "INFO"

    # BUG-014 fix: Run cleanup on check-only exit path too
    $downloadPath = $config.settings.driver_download_path
    Remove-OldDriverPackages -DownloadPath $downloadPath -KeepCount 2 -Verbose:$VerbosePreference
    exit 0
}

# --- Step 4: Create backup (system restore point) ---
if (-not $SkipBackup -and $config.settings.backup_current_driver) {
    Write-Log "" "INFO"
    Write-Log "--- Creating System Restore Point ---" "INFO"

    $backupResult = Backup-CurrentDriver -Description "Pre-NVIDIA Driver Update $(Get-Date -Format 'yyyy-MM-dd')"
    if ($backupResult) {
        Write-Log "System restore point created successfully." "SUCCESS"
    }
    else {
        Write-Log "Could not create restore point. Proceeding anyway." "WARN"
    }
}

# --- Step 5: Download and install drivers ---
Write-Log "" "INFO"
Write-Log "--- Driver Download and Installation ---" "INFO"

$downloadPath = $config.settings.driver_download_path
$installResults = @()
$rebootRequired = $false

foreach ($item in $downloadQueue) {
    $driver = $item.LatestDriver

    Write-Log "Downloading driver $($driver.Version) for: $($item.GpuNames) ..." "INFO"

    $installerPath = Get-NvidiaDriverPackage `
        -DownloadUrl $driver.DownloadUrl `
        -DestinationPath $downloadPath `
        -FileName $driver.FileName `
        -Verbose:$VerbosePreference

    if (-not $installerPath) {
        Write-Log "Download failed for $($item.GpuNames). Skipping installation." "ERROR"
        $installResults += [PSCustomObject]@{
            GpuNames = $item.GpuNames
            Version  = $driver.Version
            Success  = $false
            Message  = "Download failed"
        }
        continue
    }

    Write-Log "Download complete: $installerPath" "SUCCESS"
    Write-Log "Installing driver $($driver.Version) ..." "INFO"

    $installResult = Install-NvidiaDriver `
        -InstallerPath $installerPath `
        -CleanInstall $config.settings.clean_install `
        -Silent $config.settings.silent_install `
        -Verbose:$VerbosePreference

    $installResults += [PSCustomObject]@{
        GpuNames = $item.GpuNames
        Version  = $driver.Version
        Success  = $installResult.Success
        Message  = $installResult.Message
    }

    if ($installResult.Success) {
        Write-Log "Driver $($driver.Version) installed for $($item.GpuNames): $($installResult.Message)" "SUCCESS"
    }
    else {
        Write-Log "Installation failed for $($item.GpuNames): $($installResult.Message)" "ERROR"
    }

    if ($installResult.ExitCode -eq 1) {
        $rebootRequired = $true
    }
}

# --- Step 6: Cleanup old packages ---
Write-Log "" "INFO"
Write-Log "--- Cleanup ---" "INFO"
Remove-OldDriverPackages -DownloadPath $downloadPath -KeepCount 2 -Verbose:$VerbosePreference
Write-Log "Old driver packages cleaned up." "INFO"

# --- Step 7: Summary ---
Write-Log "" "INFO"
Write-Log "========================================" "INFO"
Write-Log "  Installation Summary" "INFO"
Write-Log "========================================" "INFO"

$successCount = ($installResults | Where-Object { $_.Success }).Count
$failCount    = ($installResults | Where-Object { -not $_.Success }).Count

foreach ($result in $installResults) {
    $icon = if ($result.Success) { "[+]" } else { "[x]" }
    $color = if ($result.Success) { "SUCCESS" } else { "ERROR" }
    Write-Log "  $icon $($result.GpuNames) -> v$($result.Version): $($result.Message)" $color
}

Write-Log "" "INFO"
Write-Log "Results: $successCount succeeded, $failCount failed out of $($installResults.Count) total." $(if ($failCount -eq 0) { "SUCCESS" } else { "WARN" })

if ($rebootRequired -and $config.settings.reboot_after_install) {
    Write-Log "" "WARN"
    Write-Log "A reboot is required to complete the installation." "WARN"
    Write-Log "System will reboot in 30 seconds. Press Ctrl+C to cancel." "WARN"
    Start-Sleep -Seconds 30
    Restart-Computer -Force
}
elseif ($rebootRequired) {
    Write-Log "" "WARN"
    Write-Log "A reboot is required to complete the installation." "WARN"
    Write-Log "Please reboot the system at your earliest convenience." "WARN"
}

Write-Log "" "INFO"
Write-Log "NVIDIA Driver Manager finished." "SUCCESS"
exit 0
