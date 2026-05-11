#Requires -Version 5.1
<#
.SYNOPSIS
    Driver download and installation module for NVIDIA Driver Manager.
.DESCRIPTION
    Handles querying the NVIDIA API for latest driver versions, downloading
    driver packages, and performing silent installations for each detected GPU.
#>

function Get-LatestNvidiaDriver {
    <#
    .SYNOPSIS
        Queries the NVIDIA driver lookup API for the latest driver for a given GPU.
    .PARAMETER ApiUrl
        Base URL for the NVIDIA Ajax Driver Service API.
    .PARAMETER ProductSeriesId
        NVIDIA product series ID (e.g., "10" for GeForce 10 Series).
    .PARAMETER ProductId
        NVIDIA product ID (e.g., "101" for GTX 1080).
    .PARAMETER OsId
        OS identifier ("57" = Windows 10 64-bit).
    .PARAMETER LanguageId
        Language identifier ("1" = English US).
    .PARAMETER DriverType
        "standard" or "dch". Default is "standard".
    .PARAMETER AllowBeta
        If true, include beta drivers.
    .OUTPUTS
        PSCustomObject with driver version, download URL, release date, etc.
    #>
    [CmdletBinding()]
    param(
        [string]$ApiUrl = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php",
        [Parameter(Mandatory)][string]$ProductSeriesId,
        [Parameter(Mandatory)][string]$ProductId,
        [Parameter(Mandatory)][string]$OsId,
        [Parameter(Mandatory)][string]$LanguageId,
        [string]$DriverType = "standard",
        [bool]$AllowBeta = $false
    )

    # NVIDIA driver lookup parameters
    # pfid = product family id, pid = product id, osid = OS id, lid = language id
    # dch: 1 = DCH, 0 = standard/Game Ready (BUG-007 fix: corrected comment)
    # whql = 1 for WHQL certified only
    $dtcId = if ($DriverType -eq "dch") { "1" } else { "0" }
    $whql = if ($AllowBeta) { "0" } else { "1" }

    # BUG-006 fix: Use $ApiUrl parameter instead of hardcoded URL
    $lookupUrl = $ApiUrl +
        "?func=DriverManualLookup" +
        "&pfid=$ProductSeriesId" +
        "&pid=$ProductId" +
        "&osID=$OsId" +
        "&languageCode=$LanguageId" +
        "&isWHQL=$whql" +
        "&dch=$dtcId" +
        "&sort1=0" +
        "&numberOfResults=1"

    Write-Verbose "[Driver Lookup] Querying: $lookupUrl"

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $response = Invoke-RestMethod -Uri $lookupUrl -Method Get -TimeoutSec 30

        if ($response -and $response.IDS -and $response.IDS.downloadInfo) {
            $info = $response.IDS.downloadInfo
            $result = [PSCustomObject]@{
                Version      = $info.Version
                DownloadUrl  = $info.DownloadURL
                ReleaseDate  = $info.ReleaseDateTime
                FileName     = $info.DownloadURL -replace '^.*/', ''
                Details      = $info.Details
                Success      = $true
            }
            Write-Verbose "[Driver Lookup] Latest version: $($result.Version)"
            return $result
        }
        else {
            Write-Warning "[Driver Lookup] No driver found in API response."
            return [PSCustomObject]@{ Success = $false; Version = $null; DownloadUrl = $null }
        }
    }
    catch {
        Write-Error "[Driver Lookup] API request failed: $_"
        return [PSCustomObject]@{ Success = $false; Version = $null; DownloadUrl = $null }
    }
}

function Compare-DriverVersion {
    <#
    .SYNOPSIS
        Compares installed driver version to the latest available.
    .PARAMETER InstalledVersion
        Currently installed NVIDIA driver version (e.g., "536.67").
    .PARAMETER LatestVersion
        Latest available NVIDIA driver version (e.g., "537.42").
    .OUTPUTS
        PSCustomObject indicating if an update is needed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][string]$InstalledVersion,
        [Parameter(Mandatory)][string]$LatestVersion
    )

    if ([string]::IsNullOrEmpty($InstalledVersion)) {
        return [PSCustomObject]@{
            NeedsUpdate     = $true
            InstalledVersion = "Unknown"
            LatestVersion   = $LatestVersion
            Message         = "No installed version detected. Install recommended."
        }
    }

    try {
        $installed = [version]($InstalledVersion -replace '(\d+)\.(\d+)', '$1.$2.0.0')
        $latest    = [version]($LatestVersion -replace '(\d+)\.(\d+)', '$1.$2.0.0')

        if ($latest -gt $installed) {
            return [PSCustomObject]@{
                NeedsUpdate      = $true
                InstalledVersion = $InstalledVersion
                LatestVersion    = $LatestVersion
                Message          = "Update available: $InstalledVersion -> $LatestVersion"
            }
        }
        else {
            return [PSCustomObject]@{
                NeedsUpdate      = $false
                InstalledVersion = $InstalledVersion
                LatestVersion    = $LatestVersion
                Message          = "Driver is up to date ($InstalledVersion)."
            }
        }
    }
    catch {
        Write-Warning "[Version Compare] Could not parse versions. Recommending update."
        return [PSCustomObject]@{
            NeedsUpdate      = $true
            InstalledVersion = $InstalledVersion
            LatestVersion    = $LatestVersion
            Message          = "Version comparison failed. Update recommended."
        }
    }
}

function Get-NvidiaDriverPackage {
    <#
    .SYNOPSIS
        Downloads an NVIDIA driver package.
    .PARAMETER DownloadUrl
        Direct URL to the driver .exe file.
    .PARAMETER DestinationPath
        Local folder to save the downloaded file.
    .PARAMETER FileName
        Name for the downloaded file.
    .PARAMETER MinimumSizeMB
        Minimum expected file size in MB to consider a cached file valid. Default 100.
    .OUTPUTS
        Full path to the downloaded file, or $null on failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DownloadUrl,
        [Parameter(Mandatory)][string]$DestinationPath,
        [string]$FileName,
        [int]$MinimumSizeMB = 100
    )

    if (-not (Test-Path $DestinationPath)) {
        New-Item -ItemType Directory -Path $DestinationPath -Force | Out-Null
        Write-Verbose "[Download] Created directory: $DestinationPath"
    }

    if ([string]::IsNullOrEmpty($FileName)) {
        $FileName = $DownloadUrl -replace '^.*/', ''
    }

    $fullPath = Join-Path $DestinationPath $FileName

    # BUG-008 fix: Raise minimum threshold from 1 MB to configurable (default 100 MB).
    # NVIDIA driver packages are typically 500-600 MB. A partial/corrupt download must
    # not be accepted as valid.
    $minimumBytes = $MinimumSizeMB * 1MB
    if ((Test-Path $fullPath) -and ((Get-Item $fullPath).Length -gt $minimumBytes)) {
        Write-Verbose "[Download] File already exists and meets size threshold (>$MinimumSizeMB MB): $fullPath (skipping download)"
        return $fullPath
    }

    Write-Verbose "[Download] Downloading from: $DownloadUrl"
    Write-Verbose "[Download] Saving to: $fullPath"

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

        # BUG-011 fix: Only create WebClient when needed (inside catch).
        # BUG-012 fix: Removed dead $useBits flag and unreachable else branch.
        try {
            Start-BitsTransfer -Source $DownloadUrl -Destination $fullPath -Description "Downloading NVIDIA Driver" -ErrorAction Stop
        }
        catch {
            Write-Warning "[Download] BITS transfer failed, falling back to WebClient: $_"
            $webClient = $null
            try {
                $webClient = New-Object System.Net.WebClient
                $webClient.Headers.Add("User-Agent", "NvidiaDriverManager/1.0")
                $webClient.DownloadFile($DownloadUrl, $fullPath)
            }
            finally {
                if ($webClient) { $webClient.Dispose() }
            }
        }

        if (Test-Path $fullPath) {
            $sizeMB = [math]::Round((Get-Item $fullPath).Length / 1MB, 2)
            Write-Verbose "[Download] Complete. File size: ${sizeMB} MB"
            return $fullPath
        }
        else {
            Write-Error "[Download] File not found after download attempt."
            return $null
        }
    }
    catch {
        Write-Error "[Download] Failed: $_"
        return $null
    }
}

function Install-NvidiaDriver {
    <#
    .SYNOPSIS
        Silently installs an NVIDIA driver package.
    .PARAMETER InstallerPath
        Path to the downloaded driver .exe installer.
    .PARAMETER CleanInstall
        If true, performs a clean installation (removes previous settings).
    .PARAMETER Silent
        If true, runs installer in silent mode.
    .OUTPUTS
        PSCustomObject with installation result (always includes Success, ExitCode, Message).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallerPath,
        [bool]$CleanInstall = $true,
        [bool]$Silent = $true
    )

    # BUG-003 fix: All return paths now include ExitCode for consistent interface
    if (-not (Test-Path $InstallerPath)) {
        Write-Error "[Install] Installer not found: $InstallerPath"
        return [PSCustomObject]@{ Success = $false; ExitCode = -1; Message = "Installer not found: $InstallerPath" }
    }

    # Build installer arguments
    # -s = silent, -clean = clean install, -noreboot = do not auto-reboot
    $arguments = @()
    if ($Silent) { $arguments += "-s" }
    if ($CleanInstall) { $arguments += "-clean" }
    $arguments += "-noreboot"
    $arguments += "-noeula"

    $argString = $arguments -join " "
    Write-Verbose "[Install] Running: `"$InstallerPath`" $argString"

    try {
        $process = Start-Process -FilePath $InstallerPath -ArgumentList $argString -Wait -PassThru -NoNewWindow

        switch ($process.ExitCode) {
            0 {
                $msg = "Driver installed successfully."
                Write-Verbose "[Install] $msg"
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Message = $msg }
            }
            1 {
                $msg = "Installation completed but a reboot is required."
                Write-Verbose "[Install] $msg"
                return [PSCustomObject]@{ Success = $true; ExitCode = 1; Message = $msg }
            }
            default {
                $msg = "Installation finished with exit code: $($process.ExitCode)"
                Write-Warning "[Install] $msg"
                return [PSCustomObject]@{ Success = $false; ExitCode = $process.ExitCode; Message = $msg }
            }
        }
    }
    catch {
        Write-Error "[Install] Execution failed: $_"
        return [PSCustomObject]@{ Success = $false; ExitCode = -1; Message = $_.Exception.Message }
    }
}

function Backup-CurrentDriver {
    <#
    .SYNOPSIS
        Creates a system restore point before driver installation.
    .PARAMETER Description
        Description for the restore point.
    .OUTPUTS
        Boolean indicating success.
    #>
    [CmdletBinding()]
    param(
        [string]$Description = "Pre-NVIDIA Driver Update"
    )

    Write-Verbose "[Backup] Creating system restore point: $Description"

    try {
        # Enable System Restore on C: if not already enabled
        Enable-ComputerRestore -Drive "C:\" -ErrorAction SilentlyContinue

        Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Write-Verbose "[Backup] Restore point created successfully."
        return $true
    }
    catch {
        Write-Warning "[Backup] Failed to create restore point: $_"
        return $false
    }
}

function Remove-OldDriverPackages {
    <#
    .SYNOPSIS
        Cleans up old downloaded driver packages, keeping the most recent.
    .PARAMETER DownloadPath
        Path to the driver download folder.
    .PARAMETER KeepCount
        Number of recent packages to keep.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DownloadPath,
        [int]$KeepCount = 2
    )

    if (-not (Test-Path $DownloadPath)) { return }

    $files = Get-ChildItem -Path $DownloadPath -Filter "*.exe" |
        Sort-Object LastWriteTime -Descending

    if ($files.Count -le $KeepCount) {
        Write-Verbose "[Cleanup] Only $($files.Count) package(s) found. Nothing to clean."
        return
    }

    $toRemove = $files | Select-Object -Skip $KeepCount
    foreach ($file in $toRemove) {
        Write-Verbose "[Cleanup] Removing old package: $($file.Name)"
        Remove-Item $file.FullName -Force -ErrorAction SilentlyContinue
    }
}

Export-ModuleMember -Function Get-LatestNvidiaDriver, Compare-DriverVersion, Get-NvidiaDriverPackage, Install-NvidiaDriver, Backup-CurrentDriver, Remove-OldDriverPackages
