#Requires -Version 5.1
<#
.SYNOPSIS
    GPU detection module for NVIDIA Driver Manager.
.DESCRIPTION
    Detects all NVIDIA GPUs installed in the system, retrieves hardware IDs,
    current driver versions, and maps them to known GPU models.
#>

function Get-NvidiaGpuList {
    <#
    .SYNOPSIS
        Enumerates all NVIDIA GPUs in the system.
    .OUTPUTS
        Array of PSCustomObject with GPU details.
    #>
    [CmdletBinding()]
    param()

    Write-Verbose "[GPU Detection] Scanning for NVIDIA GPUs..."

    $gpus = @()

    # Query WMI for NVIDIA display adapters
    $videoControllers = @(Get-CimInstance -ClassName Win32_VideoController |
        Where-Object { $_.Name -match "NVIDIA" })

    if ($videoControllers.Count -eq 0) {
        Write-Warning "No NVIDIA GPUs detected via WMI."
        return $gpus
    }

    foreach ($vc in $videoControllers) {
        # Extract PCI device/vendor IDs from PNPDeviceID
        # Format: PCI\VEN_10DE&DEV_1B80&SUBSYS_...
        $pnpId = $vc.PNPDeviceID
        $deviceId = $null
        $vendorId = $null

        if ($pnpId -match 'VEN_([0-9A-Fa-f]{4})') {
            $vendorId = $Matches[1].ToUpper()
        }
        if ($pnpId -match 'DEV_([0-9A-Fa-f]{4})') {
            $deviceId = $Matches[1].ToUpper()
        }

        # Parse current driver version
        # NVIDIA uses format like 31.0.15.3667 -> last 5 digits = 536.67
        $rawVersion = $vc.DriverVersion
        $nvidiaVersion = $null
        if ($rawVersion -match '(\d+)\.(\d+)\.(\d+)\.(\d+)') {
            $lastTwo = $Matches[3].Substring($Matches[3].Length - 1) + $Matches[4]
            if ($lastTwo.Length -ge 5) {
                $major = $lastTwo.Substring(0, 3)
                $minor = $lastTwo.Substring(3)
                $nvidiaVersion = "$major.$minor"
            }
        }

        # BUG-005 fix: Win32_VideoController.AdapterRAM is uint32, overflows for >4GB.
        # Use registry qwMemorySize (uint64) or fall back to AdapterRAM.
        $adapterRamGB = $null
        try {
            $regPath = "HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
            $regKeys = Get-ChildItem -Path $regPath -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '\\\d{4}$' }

            foreach ($key in $regKeys) {
                $matchingId = (Get-ItemProperty -Path $key.PSPath -Name "MatchingDeviceId" -ErrorAction SilentlyContinue).MatchingDeviceId
                if ($matchingId -and $pnpId -and $matchingId -match "dev_$deviceId") {
                    $qwMem = (Get-ItemProperty -Path $key.PSPath -Name "HardwareInformation.qwMemorySize" -ErrorAction SilentlyContinue)."HardwareInformation.qwMemorySize"
                    if ($qwMem -and $qwMem -gt 0) {
                        $adapterRamGB = [math]::Round([int64]$qwMem / 1GB, 2)
                        break
                    }
                }
            }
        }
        catch {
            Write-Verbose "[GPU Detection] Registry VRAM lookup failed: $_"
        }

        # Fallback to WMI value if registry lookup didn't work
        if (-not $adapterRamGB -and $vc.AdapterRAM -and $vc.AdapterRAM -gt 0) {
            $adapterRamGB = [math]::Round($vc.AdapterRAM / 1GB, 2)
        }

        $gpuInfo = [PSCustomObject]@{
            Name              = $vc.Name
            DeviceId          = $deviceId
            VendorId          = $vendorId
            PNPDeviceID       = $pnpId
            RawDriverVersion  = $rawVersion
            NvidiaVersion     = $nvidiaVersion
            AdapterRAM_GB     = $adapterRamGB
            DriverDate        = $vc.DriverDate
            Status            = $vc.Status
            VideoProcessor    = $vc.VideoProcessor
        }

        $gpus += $gpuInfo
        Write-Verbose "[GPU Detection] Found: $($gpuInfo.Name) | DeviceID: $($gpuInfo.DeviceId) | Driver: $($gpuInfo.NvidiaVersion)"
    }

    # Always return an array to avoid single-object unwrapping
    return ,$gpus
}

function Get-GpuConfigMapping {
    <#
    .SYNOPSIS
        Maps detected GPUs to entries in config.json using device IDs.
    .PARAMETER GpuList
        Array of GPU info objects from Get-NvidiaGpuList.
    .PARAMETER Config
        Parsed config.json object.
    .OUTPUTS
        Array of PSCustomObject with GPU + config mapping.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [array]$GpuList,

        [Parameter(Mandatory)]
        [PSCustomObject]$Config
    )

    $mappedGpus = @()

    foreach ($gpu in $GpuList) {
        $matched = $false
        foreach ($gpuName in $Config.supported_gpus.PSObject.Properties) {
            $configGpu = $gpuName.Value
            if ($gpu.DeviceId -eq $configGpu.device_id) {
                $mappedGpus += [PSCustomObject]@{
                    GpuName           = $gpuName.Name
                    DetectedName      = $gpu.Name
                    DeviceId          = $gpu.DeviceId
                    CurrentVersion    = $gpu.NvidiaVersion
                    RawDriverVersion  = $gpu.RawDriverVersion
                    ProductSeriesId   = $configGpu.product_series_id
                    ProductId         = $configGpu.product_id
                    OsId              = $configGpu.os_id
                    LanguageId        = $configGpu.language_id
                    AdapterRAM_GB     = $gpu.AdapterRAM_GB
                    Status            = $gpu.Status
                }
                $matched = $true
                Write-Verbose "[GPU Mapping] Matched '$($gpu.Name)' -> Config entry '$($gpuName.Name)'"
                break
            }
        }

        if (-not $matched) {
            Write-Warning "[GPU Mapping] No config entry found for GPU '$($gpu.Name)' (DeviceID: $($gpu.DeviceId)). Skipping."
        }
    }

    return ,$mappedGpus
}

function Test-NvidiaGpuPresent {
    <#
    .SYNOPSIS
        Quick check if any NVIDIA GPU is present.
    .OUTPUTS
        Boolean
    #>
    [CmdletBinding()]
    param()

    # BUG-001 fix: Wrap in @() to force array context so .Count works with 1 result
    $count = @(Get-CimInstance -ClassName Win32_VideoController |
        Where-Object { $_.Name -match "NVIDIA" }).Count

    return ($count -gt 0)
}

Export-ModuleMember -Function Get-NvidiaGpuList, Get-GpuConfigMapping, Test-NvidiaGpuPresent
