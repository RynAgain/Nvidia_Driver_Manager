# Feature Tracker - NVIDIA Driver Manager v1.0

Code review conducted 2026-05-11. Looks like an LLM wrote this. The usual suspects: dead code, off-by-one thinking, resource leaks, and a handful of things that silently break on real hardware. Logged in priority order -- P1 breaks functionality, P2 produces wrong output, P3 is code smell / dead code.

---

## Bug List

### P1 - Critical (breaks functionality on real systems)

- [x] **BUG-001**: `Test-NvidiaGpuPresent` returns `$false` for single GPU
  - File: [`modules/Get-GpuInfo.psm1`](modules/Get-GpuInfo.psm1:144)
  - `Where-Object` returns a single object (not array) when one GPU exists. Calling `.Count` on a non-array `PSCustomObject` returns `$null` in PS 5.1, which evaluates falsy. A mining rig with one NVIDIA card passes `Test-NvidiaGpuPresent` returning `$false`, and the main script exits with "No NVIDIA GPUs detected."
  - Fix: Wrapped in `@()` to force array context.
  - **RESOLVED** -- wrapped pipeline result in `@()` at line 163.

- [x] **BUG-002**: `$detectedGpus.Count` is `$null` for single GPU in main script
  - File: [`Manage-NvidiaDrivers.ps1`](Manage-NvidiaDrivers.ps1:117)
  - Same root cause as BUG-001. `Get-NvidiaGpuList` returns a bare object for one GPU. `.Count` is `$null`. Log message says "Detected  NVIDIA GPU(s)" (blank count). Also `$mappedGpus.Count` on line 129 has the same problem.
  - Fix: Both `Get-NvidiaGpuList` and `Get-GpuConfigMapping` now use `,` unary operator to return arrays. Call sites also wrap in `@()`.
  - **RESOLVED** -- function returns use `,$gpus` and call sites use `@()` wrapping.

- [x] **BUG-003**: `Install-NvidiaDriver` missing `ExitCode` on early-error return
  - File: [`modules/Install-NvidiaDriver.psm1`](modules/Install-NvidiaDriver.psm1:244)
  - When installer path doesn't exist, returns `@{ Success = $false; Message = "..." }` without an `ExitCode` property. The caller checks `$installResult.ExitCode -eq 1`.
  - Fix: Added `ExitCode = -1` to all return paths.
  - **RESOLVED** -- all return objects now include `ExitCode`.

- [x] **BUG-004**: `-Verbose` parameter shadows `[CmdletBinding()]` common parameter
  - File: [`Manage-NvidiaDrivers.ps1`](Manage-NvidiaDrivers.ps1:20)
  - Declaring `[switch]$Verbose` as an explicit parameter when `[CmdletBinding()]` is present shadows the built-in `-Verbose` common parameter.
  - Fix: Removed the explicit `$Verbose` parameter.
  - **RESOLVED** -- removed from param block.

- [x] **BUG-005**: AdapterRAM reports incorrect values for GPUs with >4 GB VRAM
  - File: [`modules/Get-GpuInfo.psm1`](modules/Get-GpuInfo.psm1:67)
  - `Win32_VideoController.AdapterRAM` is a `uint32` (max ~4.29 GB). The GTX 1080 has 8 GB, the 1080 Ti has 11 GB.
  - Fix: Added registry lookup for `HardwareInformation.qwMemorySize` (uint64) with WMI fallback.
  - **RESOLVED** -- registry-based VRAM detection added with fallback.

### P2 - Significant (wrong output / misleading behavior)

- [x] **BUG-006**: Hardcoded NVIDIA API URL ignores `config.json` nvidia_api section
  - File: [`modules/Install-NvidiaDriver.psm1`](modules/Install-NvidiaDriver.psm1:46), [`config.json`](config.json:31)
  - `config.json` defines `nvidia_api.driver_lookup_url` but `Get-LatestNvidiaDriver` hardcodes the URL.
  - Fix: Added `-ApiUrl` parameter to `Get-LatestNvidiaDriver`. Main script reads from config and passes it through.
  - **RESOLVED** -- new `ApiUrl` parameter with config passthrough.

- [x] **BUG-007**: Comment/code mismatch on `dch` parameter semantics
  - File: [`modules/Install-NvidiaDriver.psm1`](modules/Install-NvidiaDriver.psm1:41)
  - Comment said "1 = standard/Game Ready, 0 = DCH" but code correctly used `1` for DCH.
  - Fix: Corrected comment to "1 = DCH, 0 = standard/Game Ready".
  - **RESOLVED** -- comment fixed.

- [x] **BUG-008**: Cached download accepts files >1 MB as valid, threshold too low
  - File: [`modules/Install-NvidiaDriver.psm1`](modules/Install-NvidiaDriver.psm1:177)
  - NVIDIA driver packages are ~500-600 MB. The 1 MB threshold treated partial/corrupt downloads as valid.
  - Fix: Changed default threshold to 100 MB. Added configurable `MinimumSizeMB` parameter.
  - **RESOLVED** -- threshold raised to 100 MB with `-MinimumSizeMB` parameter.

- [x] **BUG-009**: All API failures + no updates = "All drivers up to date" (false positive)
  - File: [`Manage-NvidiaDrivers.ps1`](Manage-NvidiaDrivers.ps1:197)
  - If every API call fails, `$allUpToDate` stays `$true` and script reports success.
  - Fix: Added `$apiChecksAttempted`/`$apiChecksSucceeded` counters. If all fail, report error and exit 1.
  - **RESOLVED** -- API success tracking with error exit on total failure.

- [x] **BUG-010**: Scheduled task status shows config interval, not actual registered interval
  - File: [`Setup-ScheduledTask.ps1`](Setup-ScheduledTask.ps1:63)
  - `Show-TaskStatus` displayed `$IntervalHours` from config instead of actual registered trigger interval.
  - Fix: Now reads `$task.Triggers[0].Repetition.Interval` and parses the ISO 8601 duration.
  - **RESOLVED** -- reads actual trigger repetition interval.

### P3 - Low (dead code / resource leaks / style)

- [x] **BUG-011**: WebClient created and never disposed, even when BITS succeeds
  - File: [`modules/Install-NvidiaDriver.psm1`](modules/Install-NvidiaDriver.psm1:188)
  - `System.Net.WebClient` was instantiated unconditionally and never disposed.
  - Fix: Moved creation into catch block with `finally { .Dispose() }`.
  - **RESOLVED** -- WebClient only created when BITS fails, properly disposed.

- [x] **BUG-012**: `$useBits` is hardcoded `$true`, else branch is unreachable dead code
  - File: [`modules/Install-NvidiaDriver.psm1`](modules/Install-NvidiaDriver.psm1:192)
  - The else block could never execute.
  - Fix: Removed the flag and dead else branch. BITS try / WebClient catch is the only code path now.
  - **RESOLVED** -- dead code removed.

- [x] **BUG-013**: Redundant admin check when `#Requires -RunAsAdministrator` is present
  - File: [`Manage-NvidiaDrivers.ps1`](Manage-NvidiaDrivers.ps1:98), [`Setup-ScheduledTask.ps1`](Setup-ScheduledTask.ps1:148)
  - `#Requires -RunAsAdministrator` already prevents non-admin execution. Manual checks were dead code.
  - Fix: Removed manual `IsInRole(Administrator)` checks from both scripts.
  - **RESOLVED** -- removed from both files.

- [x] **BUG-014**: Driver package cleanup only runs after install, not on check-only or up-to-date paths
  - File: [`Manage-NvidiaDrivers.ps1`](Manage-NvidiaDrivers.ps1:289)
  - Old packages accumulated when using `-CheckOnly` or when drivers were up to date.
  - Fix: Added `Remove-OldDriverPackages` calls to all exit paths (up-to-date, check-only, API failure).
  - **RESOLVED** -- cleanup runs on every exit path.

---

## Summary

| Priority | Count | Fixed | Remaining |
|----------|-------|-------|-----------|
| P1       | 5     | 5     | 0         |
| P2       | 5     | 5     | 0         |
| P3       | 4     | 4     | 0         |
| **Total**| **14**| **14**| **0**     |

---

*All 14 bugs resolved on 2026-05-11. Unit tests added in `tests/` directory.*
