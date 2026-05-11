# NVIDIA Driver Manager

Automated NVIDIA GPU driver management for Windows 10 mining rigs with mixed GPU configurations (GTX 1080 + GTX 1080 Ti).

---

## Project Structure

```
Nvidia_Driver_Manager/
|-- Manage-NvidiaDrivers.ps1      Main driver management script
|-- Setup-ScheduledTask.ps1       Scheduled task registration
|-- config.json                   GPU + settings configuration
|-- README.md                     This file
|-- modules/
|   |-- Get-GpuInfo.psm1         GPU detection and mapping
|   |-- Install-NvidiaDriver.psm1 Driver download and installation
|-- logs/                         Log output (auto-created)
```

---

## Requirements

- Windows 10 (64-bit)
- PowerShell 5.1+
- Administrator privileges
- Internet connection (for NVIDIA driver API and downloads)
- NVIDIA GTX 1080 and/or GTX 1080 Ti installed

---

## Quick Start

### 1. One-time manual run

Open PowerShell **as Administrator** and run:

```powershell
Set-ExecutionPolicy -ExecutionPolicy Bypass -Scope Process -Force
.\Manage-NvidiaDrivers.ps1
```

### 2. Check for updates without installing

```powershell
.\Manage-NvidiaDrivers.ps1 -CheckOnly
```

### 3. Force reinstall (even if current)

```powershell
.\Manage-NvidiaDrivers.ps1 -Force
```

### 4. Skip system restore point creation

```powershell
.\Manage-NvidiaDrivers.ps1 -SkipBackup
```

---

## Scheduled Task (Automatic Updates)

### Register the task (runs every 24 hours by default)

```powershell
.\Setup-ScheduledTask.ps1 -Register
```

### Custom interval (e.g., every 12 hours)

```powershell
.\Setup-ScheduledTask.ps1 -Register -IntervalHours 12
```

### Check task status

```powershell
.\Setup-ScheduledTask.ps1 -Status
```

### Remove the scheduled task

```powershell
.\Setup-ScheduledTask.ps1 -Unregister
```

The scheduled task runs as `SYSTEM` with highest privileges, so driver installations proceed without user interaction.

---

## Configuration

Edit [`config.json`](config.json) to customize behavior:

### Settings

| Key                    | Default              | Description                                      |
|------------------------|----------------------|--------------------------------------------------|
| `driver_download_path` | `C:\NvidiaDrivers`   | Where driver .exe files are saved                |
| `log_path`             | `.\logs`             | Log file output directory                        |
| `clean_install`        | `true`               | Remove previous driver settings on install       |
| `silent_install`       | `true`               | Run installer with no UI                         |
| `reboot_after_install` | `false`              | Auto-reboot after install (30s delay)            |
| `check_interval_hours` | `24`                 | Default interval for scheduled task              |
| `backup_current_driver`| `true`               | Create system restore point before install       |
| `driver_type`          | `"standard"`         | `"standard"` (Game Ready) or `"dch"`             |
| `allow_beta_drivers`   | `false`              | Include non-WHQL beta drivers                    |

### Supported GPUs

The `supported_gpus` section maps NVIDIA device IDs to API lookup parameters. The default configuration includes:

- **GTX 1080** -- Device ID `1B80`
- **GTX 1080 Ti** -- Device ID `1B06`

To add more GPUs, add entries with the correct `device_id`, `product_series_id`, `product_id`, `os_id`, and `language_id` from NVIDIA's driver download page.

---

## How It Works

1. **Detection** -- Queries `Win32_VideoController` via WMI for all NVIDIA GPUs. Extracts PCI device IDs from `PNPDeviceID`.

2. **Mapping** -- Matches detected device IDs against entries in `config.json` to determine which driver lookup parameters to use.

3. **Version Check** -- Calls the NVIDIA Ajax Driver Service API to find the latest available driver version for each GPU product ID.

4. **Comparison** -- Parses the installed driver version from the WMI raw version string and compares it to the latest available.

5. **Backup** -- Optionally creates a Windows System Restore point before making changes.

6. **Download** -- Uses BITS Transfer (with WebClient fallback) to download the driver package. Skips download if the file already exists.

7. **Installation** -- Runs the NVIDIA installer silently with `-s -clean -noreboot -noeula` flags.

8. **Cleanup** -- Removes old driver packages from the download directory, keeping the 2 most recent.

---

## Logs

Log files are written to `.\logs\` (or the path specified in `config.json`). Each run creates a timestamped file:

```
logs/nvidia_driver_manager_20250510_221800.log
```

Log format:
```
2025-05-10 22:18:00 [i] Detected 2 NVIDIA GPU(s):
2025-05-10 22:18:00 [i]   -> NVIDIA GeForce GTX 1080 | DeviceID: 1B80 | Driver: 536.67 | VRAM: 8 GB
2025-05-10 22:18:00 [i]   -> NVIDIA GeForce GTX 1080 Ti | DeviceID: 1B06 | Driver: 536.67 | VRAM: 11 GB
2025-05-10 22:18:05 [!] GTX 1080: Update available: 536.67 -> 537.42
2025-05-10 22:18:05 [!] GTX 1080 Ti: Update available: 536.67 -> 537.42
2025-05-10 22:20:30 [+] Driver 537.42 installed for GTX 1080, GTX 1080 Ti: Driver installed successfully.
```

Level indicators:
- `[i]` -- Informational
- `[!]` -- Warning / action needed
- `[x]` -- Error
- `[+]` -- Success

---

## Troubleshooting

| Issue | Solution |
|-------|---------|
| "No NVIDIA GPUs detected" | Verify GPUs appear in Device Manager. Check WMI: `Get-CimInstance Win32_VideoController` |
| "No config entry found for GPU" | Add the GPU's device ID to `config.json`. Find IDs with: `Get-CimInstance Win32_VideoController \| Select PNPDeviceID` |
| Download fails | Check internet connectivity. Verify NVIDIA's servers are reachable. Check firewall rules for `gfwsl.geforce.com` and `us.download.nvidia.com` |
| Installation exit code != 0 | Check the log file. Common: code 2 = installer already running. Stop other NVIDIA processes and retry |
| Script won't run | Run `Set-ExecutionPolicy Bypass -Scope Process` or sign the scripts |

---

## License

This project is provided as-is for personal use on mining rigs. No warranty expressed or implied.
