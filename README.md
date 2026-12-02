# Universal Ubisoft Achievements Proxy (R1 + R2 | x86 & x64)
[![Build DLLs](https://github.com/Mofi317/Universal-Ubisoft-Achievements-Proxy/actions/workflows/build.yml/badge.svg)](https://github.com/Mofi317/Universal-Ubisoft-Achievements-Proxy/actions/workflows/build.yml)
[![Latest Release](https://img.shields.io/github/v/release/Mofi317/Universal-Ubisoft-Achievements-Proxy?label=Download%20Latest%20Release&color=brightgreen)](https://github.com/Mofi317/Universal-Ubisoft-Achievements-Proxy/releases/latest)
A lightweight, standalone DLL proxy and Windows GUI that enables automatic **Achievement Watcher** notifications and tracking for Ubisoft games using **Uplay R1** or **Uplay R2 / Ubisoft Connect R2** (both 32-bit and 64-bit), without altering game saves or requiring manual per-game compilation.

## Features

- **Universal R1 & R2 Support (32-bit & 64-bit):** Includes four prebuilt, statically linked proxy DLLs (`dist\`) covering legacy Uplay R1 (138 forwarded exports) and modern Uplay R2 / UPC R2 (96 forwarded exports) with zero external runtime dependencies.
- **Simple Dark-Mode GUI (`Run_Tool.bat`):** Auto-detects the loader DLL, protocol (`R1` / `R2`), architecture (`x86` / `x64`), and patch status. Includes presets for 17+ Ubisoft titles plus custom Steam AppID support.
- **Goldberg & GSE Ready:** Writes unlocks directly to `%APPDATA%\Goldberg SteamEmu Saves\<AppID>\achievements.json` and/or `%APPDATA%\GSE Saves\<AppID>\achievements.json` (plus optional CODEX INI and custom output paths via `uplay_ach_map.ini`).
- **Works With or Without a Steam Web API Key:** Automatically resolves official Steam achievement API names using your Steam Web API key (optional), Achievement Watcher's local schema cache, or Steam's public keyless endpoint.
- **Auto Export Verification:** During setup, `setup_game.ps1` compares the target game's DLL export table against the proxy. If a newer game exposes extra exports and MinGW/MSYS2 is installed, it automatically compiles a tailored proxy with 100% export coverage.
- **Instant Live Notification Tester:** Trigger test unlocks directly from the GUI or via `test_notification.ps1` (including standalone sandbox mode without installing a game).
- **1-Click Clean Uninstall:** Safely restores the original loader DLL (`uplay_r1_orig*.dll` / `uplay_r2_orig*.dll`) and removes all proxy files.

## Supported Loader DLLs & Example Games

| Protocol | Architecture | Supported Loader Names | Example Games (Steam AppID) |
| :--- | :---: | :--- | :--- |
| **Uplay R1** | 32-bit (`x86`) | `uplay_r1_loader.dll`, `upc_r1_loader.dll` | Far Cry 3 (`220240`), AC IV: Black Flag (`242050`) |
| **Uplay R1** | 64-bit (`x64`) | `uplay_r1_loader64.dll`, `upc_r1_loader64.dll` | Far Cry 4 (`298110`), Far Cry 5 (`552520`), Far Cry Primal (`371660`), Watch Dogs (`243470`), AC Unity (`289650`), AC Syndicate (`368500`) |
| **Uplay R2 / UPC** | 32-bit / 64-bit | `uplay_r2_loader*.dll`, `upc_r2_loader*.dll` | AC Origins (`582160`), AC Odyssey (`812140`), AC Valhalla (`2208920`), AC Mirage (`3035570`), Far Cry 6 (`2369390`), Watch Dogs 2 (`447040`), Watch Dogs: Legion (`2239550`), Ghost Recon Wildlands (`460930`), Ghost Recon Breakpoint (`2231380`) |

> **Note:** Legacy Orbit API games (`ubiorbitapi_r2_loader.dll`) do not expose standard achievement unlock APIs and are not supported.

## Requirements

- Windows 10 / 11
- [Achievement Watcher](https://github.com/xan105/Achievement-Watcher) running in the background with **Goldberg** (or **GSE**) folders enabled.
- *(Optional)* A Steam Web API key for exact 1-to-1 schema ordering on games not yet cached by Achievement Watcher.

## Quick Start (GUI)

1. Download and extract the latest release archive.
2. Double-click **`Run_Tool.bat`** to open the GUI.
3. Click **`Browse...`** and select the game directory containing the Ubisoft loader DLL (usually the game's root or `bin\` folder).
4. Choose the game from **`Game Preset`** (or type its **`Steam AppID`** manually).
5. Select your output format (**`Goldberg`** and/or **`GSE Saves`**) and click **`Install / Update`**.
6. Keep **Achievement Watcher** open in the system tray, pick a **`Test Ach #`**, and click **`Test Notification`** to verify popups.
7. Launch your game normally and play.

## Command-Line Usage (Optional)

```powershell
# Install on a game folder
powershell -ExecutionPolicy Bypass -File .\setup_game.ps1 -GameDir "C:\Games\Far Cry 5\bin" -SteamAppId 552520

# Test notification interactively (supports standalone sandbox & safe revert)
powershell -ExecutionPolicy Bypass -File .\test_notification.ps1

# Restore original game DLL and remove proxy files
powershell -ExecutionPolicy Bypass -File .\setup_game.ps1 -GameDir "C:\Games\Far Cry 5\bin" -Uninstall
