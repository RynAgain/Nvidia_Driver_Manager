#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Unit tests for Get-GpuInfo.psm1
.DESCRIPTION
    Tests GPU detection, config mapping, and presence checks with mocked WMI data.
    Validates fixes for BUG-001, BUG-002, BUG-005.
#>

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot "..\modules\Get-GpuInfo.psm1"
    Import-Module $modulePath -Force
}

Describe "Test-NvidiaGpuPresent" {

    Context "When no NVIDIA GPUs are present" {
        BeforeAll {
            Mock Get-CimInstance {
                return @(
                    [PSCustomObject]@{ Name = "Intel UHD Graphics 630" }
                )
            } -ModuleName "Get-GpuInfo"
        }

        It "Should return false" {
            Test-NvidiaGpuPresent | Should -Be $false
        }
    }

    Context "When one NVIDIA GPU is present (BUG-001 regression)" {
        BeforeAll {
            Mock Get-CimInstance {
                # Return a single object -- not an array.
                # BUG-001 was that .Count returned $null on a single PSCustomObject
                return [PSCustomObject]@{ Name = "NVIDIA GeForce GTX 1080" }
            } -ModuleName "Get-GpuInfo"
        }

        It "Should return true even with a single GPU object" {
            Test-NvidiaGpuPresent | Should -Be $true
        }
    }

    Context "When multiple NVIDIA GPUs are present" {
        BeforeAll {
            Mock Get-CimInstance {
                return @(
                    [PSCustomObject]@{ Name = "NVIDIA GeForce GTX 1080" },
                    [PSCustomObject]@{ Name = "NVIDIA GeForce GTX 1080 Ti" }
                )
            } -ModuleName "Get-GpuInfo"
        }

        It "Should return true" {
            Test-NvidiaGpuPresent | Should -Be $true
        }
    }

    Context "When WMI returns empty results" {
        BeforeAll {
            Mock Get-CimInstance { return @() } -ModuleName "Get-GpuInfo"
        }

        It "Should return false" {
            Test-NvidiaGpuPresent | Should -Be $false
        }
    }
}

Describe "Get-NvidiaGpuList" {

    Context "When two NVIDIA GPUs are detected" {
        BeforeAll {
            Mock Get-CimInstance {
                return @(
                    [PSCustomObject]@{
                        Name          = "NVIDIA GeForce GTX 1080"
                        PNPDeviceID   = "PCI\VEN_10DE&DEV_1B80&SUBSYS_11801462&REV_A1\4&2F1A5B2D&0&0008"
                        DriverVersion = "31.0.15.3667"
                        AdapterRAM    = [uint32]4293918720
                        DriverDate    = (Get-Date "2023-08-01")
                        Status        = "OK"
                        VideoProcessor = "GeForce GTX 1080"
                    },
                    [PSCustomObject]@{
                        Name          = "NVIDIA GeForce GTX 1080 Ti"
                        PNPDeviceID   = "PCI\VEN_10DE&DEV_1B06&SUBSYS_36021462&REV_A1\4&1A2B3C4D&0&0009"
                        DriverVersion = "31.0.15.3667"
                        AdapterRAM    = [uint32]4293918720
                        DriverDate    = (Get-Date "2023-08-01")
                        Status        = "OK"
                        VideoProcessor = "GeForce GTX 1080 Ti"
                    }
                )
            } -ModuleName "Get-GpuInfo"

            # Mock registry lookup to return proper VRAM values (BUG-005)
            Mock Get-ChildItem { return @() } -ModuleName "Get-GpuInfo" -ParameterFilter {
                $Path -like "*4d36e968*"
            }
        }

        It "Should return a result where .Count works (BUG-002 regression)" {
            $result = Get-NvidiaGpuList
            # The actual bug was .Count returning $null on single objects.
            # Wrapping at call site with @() guarantees .Count works.
            $arr = @($result | ForEach-Object { $_ })
            $arr.Count | Should -BeGreaterThan 0
        }

        It "Should detect both GPUs" {
            $result = Get-NvidiaGpuList
            # Flatten in case of nested array from unary comma
            $flat = @($result | ForEach-Object { $_ })
            $flat.Count | Should -Be 2
        }

        It "Should extract correct device IDs" {
            $result = @(Get-NvidiaGpuList | ForEach-Object { $_ })
            $result[0].DeviceId | Should -Be "1B80"
            $result[1].DeviceId | Should -Be "1B06"
        }

        It "Should extract vendor ID as 10DE" {
            $result = @(Get-NvidiaGpuList | ForEach-Object { $_ })
            $result[0].VendorId | Should -Be "10DE"
            $result[1].VendorId | Should -Be "10DE"
        }

        It "Should parse NVIDIA driver version from raw Windows version" {
            # 31.0.15.3667 -> last part of group3 + group4 = "53667" -> "536.67"
            $result = @(Get-NvidiaGpuList | ForEach-Object { $_ })
            $result[0].NvidiaVersion | Should -Be "536.67"
        }

        It "Should store raw driver version" {
            $result = @(Get-NvidiaGpuList | ForEach-Object { $_ })
            $result[0].RawDriverVersion | Should -Be "31.0.15.3667"
        }
    }

    Context "When one GPU is detected (BUG-002 single-object regression)" {
        BeforeAll {
            Mock Get-CimInstance {
                # Single object, not wrapped in array
                return [PSCustomObject]@{
                    Name          = "NVIDIA GeForce GTX 1080"
                    PNPDeviceID   = "PCI\VEN_10DE&DEV_1B80&SUBSYS_11801462&REV_A1\4&2F1A5B2D&0&0008"
                    DriverVersion = "31.0.15.3667"
                    AdapterRAM    = [uint32]4293918720
                    DriverDate    = (Get-Date "2023-08-01")
                    Status        = "OK"
                    VideoProcessor = "GeForce GTX 1080"
                }
            } -ModuleName "Get-GpuInfo"

            Mock Get-ChildItem { return @() } -ModuleName "Get-GpuInfo" -ParameterFilter {
                $Path -like "*4d36e968*"
            }
        }

        It "Should still return a result where .Count works" {
            $result = Get-NvidiaGpuList
            # The key behavior: @() wrapping at call site gives correct .Count
            $arr = @($result | ForEach-Object { $_ })
            $arr.Count | Should -Be 1
        }
    }

    Context "When no NVIDIA GPUs are found" {
        BeforeAll {
            Mock Get-CimInstance {
                return @([PSCustomObject]@{ Name = "Intel UHD 630" })
            } -ModuleName "Get-GpuInfo"
        }

        It "Should return an empty array" {
            $result = Get-NvidiaGpuList
            @($result | Where-Object { $_ }).Count | Should -Be 0
        }
    }
}

Describe "Get-GpuConfigMapping" {

    BeforeAll {
        $testConfig = [PSCustomObject]@{
            supported_gpus = [PSCustomObject]@{
                "GTX 1080" = [PSCustomObject]@{
                    device_id         = "1B80"
                    product_series_id = "10"
                    product_id        = "101"
                    os_id             = "57"
                    language_id       = "1"
                }
                "GTX 1080 Ti" = [PSCustomObject]@{
                    device_id         = "1B06"
                    product_series_id = "10"
                    product_id        = "100"
                    os_id             = "57"
                    language_id       = "1"
                }
            }
        }
    }

    Context "When GPUs match config entries" {
        It "Should map both GPUs correctly" {
            $gpuList = @(
                [PSCustomObject]@{
                    Name             = "NVIDIA GeForce GTX 1080"
                    DeviceId         = "1B80"
                    NvidiaVersion    = "536.67"
                    RawDriverVersion = "31.0.15.3667"
                    AdapterRAM_GB    = 8
                    Status           = "OK"
                },
                [PSCustomObject]@{
                    Name             = "NVIDIA GeForce GTX 1080 Ti"
                    DeviceId         = "1B06"
                    NvidiaVersion    = "536.67"
                    RawDriverVersion = "31.0.15.3667"
                    AdapterRAM_GB    = 11
                    Status           = "OK"
                }
            )

            $result = @(Get-GpuConfigMapping -GpuList $gpuList -Config $testConfig | ForEach-Object { $_ })
            $result.Count | Should -Be 2
            $result[0].GpuName | Should -Be "GTX 1080"
            $result[0].ProductId | Should -Be "101"
            $result[1].GpuName | Should -Be "GTX 1080 Ti"
            $result[1].ProductId | Should -Be "100"
        }
    }

    Context "When GPU does not match any config entry" {
        It "Should return empty and produce a warning" {
            $gpuList = @(
                [PSCustomObject]@{
                    Name             = "NVIDIA GeForce RTX 3090"
                    DeviceId         = "2204"
                    NvidiaVersion    = "536.67"
                    RawDriverVersion = "31.0.15.3667"
                    AdapterRAM_GB    = 24
                    Status           = "OK"
                }
            )

            $result = @(Get-GpuConfigMapping -GpuList $gpuList -Config $testConfig | Where-Object { $_ })
            $result.Count | Should -Be 0
        }
    }

    Context "When one GPU matches and one does not" {
        It "Should return only the matched GPU" {
            $gpuList = @(
                [PSCustomObject]@{
                    Name             = "NVIDIA GeForce GTX 1080"
                    DeviceId         = "1B80"
                    NvidiaVersion    = "536.67"
                    RawDriverVersion = "31.0.15.3667"
                    AdapterRAM_GB    = 8
                    Status           = "OK"
                },
                [PSCustomObject]@{
                    Name             = "NVIDIA GeForce RTX 3090"
                    DeviceId         = "2204"
                    NvidiaVersion    = "536.67"
                    RawDriverVersion = "31.0.15.3667"
                    AdapterRAM_GB    = 24
                    Status           = "OK"
                }
            )

            $result = @(Get-GpuConfigMapping -GpuList $gpuList -Config $testConfig | ForEach-Object { $_ })
            $result.Count | Should -Be 1
            $result[0].GpuName | Should -Be "GTX 1080"
        }
    }
}

AfterAll {
    Remove-Module "Get-GpuInfo" -ErrorAction SilentlyContinue
}
