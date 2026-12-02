param(
    [string]$GameDir,
    [ValidateSet("R1", "R2")]
    [string]$Protocol = "R1",
    [string]$SteamAppId,
    [string]$SteamApiKey,
    [int]$AchievementId = -1,
    [ValidateSet("Goldberg", "GSE", "Both")]
    [string]$SaveFormat = "Goldberg",
    [switch]$KeepTestUnlock,
    [string]$InternalDllCall,
    [string]$InternalMode
)

$ErrorActionPreference = "Stop"

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class UplayProxyNativeTester {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr LoadLibraryW(string lpFileName);

    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
    public static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool FreeLibrary(IntPtr hModule);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int FnR1Earn(uint achId, IntPtr overlapped);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int FnR2Unlock(IntPtr ctx, uint achId, IntPtr cb, IntPtr cbData);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int FnTestUnlock(uint achId);

    public static int InvokeDll(string dllPath, string mode, uint achId) {
        IntPtr h = LoadLibraryW(dllPath);
        if (h == IntPtr.Zero) {
            throw new Exception("LoadLibraryW failed for " + dllPath + " (Win32 Error=" + Marshal.GetLastWin32Error() + ")");
        }
        try {
            if (mode == "SafeTest") {
                IntPtr p = GetProcAddress(h, "UPLAY_PROXY_TestUnlock");
                if (p == IntPtr.Zero) throw new Exception("UPLAY_PROXY_TestUnlock not exported.");
                var fn = (FnTestUnlock)Marshal.GetDelegateForFunctionPointer(p, typeof(FnTestUnlock));
                return fn(achId);
            } else if (mode == "R1") {
                IntPtr p = GetProcAddress(h, "UPLAY_ACH_EarnAchievement");
                if (p == IntPtr.Zero) throw new Exception("UPLAY_ACH_EarnAchievement not exported.");
                var fn = (FnR1Earn)Marshal.GetDelegateForFunctionPointer(p, typeof(FnR1Earn));
                return fn(achId, IntPtr.Zero);
            } else {
                IntPtr p = GetProcAddress(h, "UPC_AchievementUnlock");
                if (p == IntPtr.Zero) throw new Exception("UPC_AchievementUnlock not exported.");
                var fn = (FnR2Unlock)Marshal.GetDelegateForFunctionPointer(p, typeof(FnR2Unlock));
                return fn(IntPtr.Zero, achId, IntPtr.Zero, IntPtr.Zero);
            }
        } finally {
            FreeLibrary(h);
        }
    }
}
"@

# Internal worker mode (used for 32-bit delegation via SysWOW64 PowerShell)
if ($InternalDllCall) {
    $res = [UplayProxyNativeTester]::InvokeDll($InternalDllCall, $InternalMode, [uint32]$AchievementId)
    Write-Host "[DLL CALL] $InternalMode($AchievementId) returned: $res" -ForegroundColor Green
    exit 0
}

function Get-PeArchSimple([string]$FilePath) {
    $b = [System.IO.File]::ReadAllBytes($FilePath)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    $m = [BitConverter]::ToUInt16($b, $pe + 4)
    if ($m -eq 0x8664) { return "x64" }
    if ($m -eq 0x014C) { return "x86" }
    return "UNKNOWN"
}

function Try-GetSteamApiKeyFromAw {
    $cfgDir = Join-Path $env:APPDATA "Achievement Watcher\cfg"
    if (-not (Test-Path -LiteralPath $cfgDir)) { return $null }
    $files = Get-ChildItem -LiteralPath $cfgDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in @(".ini", ".json", ".cfg") }
    foreach ($f in $files) {
        try {
            $raw = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction SilentlyContinue
            if ($raw -match '(?i)(?:api[_]?key|key)["\s:=]+([0-9A-Fa-f]{32})\b') {
                return $Matches[1]
            }
        } catch {}
    }
    return $null
}

function Try-GetSchemaFromAwCache([string]$AppId) {
    $base = Join-Path $env:APPDATA "Achievement Watcher\steam_cache\schema"
    if (-not (Test-Path -LiteralPath $base)) { return $null }
    $hit = Get-ChildItem -LiteralPath $base -Recurse -Filter "$AppId.db" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $hit) { return $null }
    try {
        $json = Get-Content -LiteralPath $hit.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($json.achievement.list) { return $json.achievement.list }
    } catch {}
    return $null
}

function Try-GetKeylessSteamNames([string]$AppId) {
    # Public Steam Web API endpoint that requires NO API key!
    $url = "https://api.steampowered.com/ISteamUserStats/GetGlobalAchievementPercentagesForApp/v2/?gameid=$AppId"
    try {
        $resp = Invoke-RestMethod -Uri $url -Method Get
        if ($resp.achievementpercentages.achievements -and $resp.achievementpercentages.achievements.Count -gt 0) {
            return $resp.achievementpercentages.achievements
        }
    } catch {}
    return $null
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Universal Ubisoft Proxy - Live Notification Tester v2.2" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$awProcs = Get-Process -Name "watchdog", "AchievementWatcher", "nw" -ErrorAction SilentlyContinue
if ($awProcs) {
    Write-Host "[OK] Achievement Watcher / Watchdog is running." -ForegroundColor Green
} else {
    Write-Host "[WARN] Achievement Watcher Watchdog does NOT appear to be running!" -ForegroundColor Yellow
    Write-Host "       Open Achievement Watcher (and keep it running in tray) to see the popup." -ForegroundColor Yellow
}
Write-Host ""

$sandboxCreated = $false
$targetDll = $null
$callMode = "SafeTest"

if (-not $GameDir) {
    Write-Host "Choose test mode:" -ForegroundColor Cyan
    Write-Host "  [1] Quick Standalone Test - Uplay R1 64-bit (Far Cry 5 / AppID 552520) [No game or API key needed]"
    Write-Host "  [2] Quick Standalone Test - Uplay R2 64-bit (AC Origins / AppID 582160) [No game or API key needed]"
    Write-Host "  [3] Test an already configured game folder (e.g. Far Cry 3 or Far Cry 5)"
    $pick = Read-Host "Select (1, 2, or 3)"

    if ($pick -eq "3") {
        $GameDir = (Read-Host "Enter configured game folder path").Trim('"').Trim()
    } else {
        $sandboxCreated = $true
        if ($pick -eq "2") {
            $Protocol = "R2"
            if (-not $SteamAppId) { $SteamAppId = "582160" }
        } else {
            $Protocol = "R1"
            if (-not $SteamAppId) { $SteamAppId = "552520" }
        }
        $customApp = (Read-Host "Press Enter to use AppID $SteamAppId, or type another Steam AppID").Trim()
        if ($customApp -match '^\d+$') { $SteamAppId = $customApp }

        $GameDir = Join-Path $PSScriptRoot "_test_sandbox_${Protocol}_x64"
        if (Test-Path -LiteralPath $GameDir) { Remove-Item -LiteralPath $GameDir -Recurse -Force }
        New-Item -ItemType Directory -Path $GameDir | Out-Null

        $proxyName = if ($Protocol -eq "R2") { "uplay_r2_proxy64.dll" } else { "uplay_r1_proxy64.dll" }
        $dllAlias  = if ($Protocol -eq "R2") { "uplay_r2_loader64.dll" } else { "uplay_r1_loader64.dll" }
        $proxySrc  = Join-Path (Join-Path $PSScriptRoot "dist") $proxyName
        if (-not (Test-Path -LiteralPath $proxySrc)) {
            Write-Host "[ERROR] $proxySrc not found! Run build_mingw.bat first." -ForegroundColor Red
            exit 1
        }
        $targetDll = Join-Path $GameDir $dllAlias
        Copy-Item -LiteralPath $proxySrc -Destination $targetDll -Force
        $callMode = $Protocol

        # Try 1: local key file -> 2: AW config -> 3: prompt (optional)
        $keyFile = Join-Path $PSScriptRoot "steam_api_key.txt"
        if (-not $SteamApiKey -and (Test-Path -LiteralPath $keyFile)) {
            $SteamApiKey = (Get-Content -LiteralPath $keyFile -Raw).Trim()
        }
        if (-not $SteamApiKey) {
            $awKey = Try-GetSteamApiKeyFromAw
            if ($awKey) {
                $SteamApiKey = $awKey
                Write-Host "[OK] Auto-detected Steam API Key from Achievement Watcher config!" -ForegroundColor Green
            }
        }
        if (-not $SteamApiKey) {
            $SteamApiKey = (Read-Host "Enter Steam Web API Key (or press Enter to use keyless public Steam API)").Trim()
            if ($SteamApiKey) {
                $saveAns = Read-Host "Save API key locally in steam_api_key.txt? (Y/N)"
                if ($saveAns -match '^[Yy]') {
                    [System.IO.File]::WriteAllText($keyFile, $SteamApiKey, (New-Object System.Text.UTF8Encoding $false))
                }
            }
        }

        $achs = $null
        $sourceLabel = ""
        if ($SteamApiKey) {
            try {
                $url = "https://api.steampowered.com/ISteamUserStats/GetSchemaForGame/v2/?key=$SteamApiKey&appid=$SteamAppId"
                $resp = Invoke-RestMethod -Uri $url -Method Get
                $achs = $resp.game.availableGameStats.achievements
                if ($achs -and $achs.Count -gt 0) { $sourceLabel = "Steam Web API" }
            } catch {
                Write-Host "[WARN] Steam Web API failed: $_" -ForegroundColor Yellow
            }
        }
        if (-not $achs) {
            $achs = Try-GetSchemaFromAwCache $SteamAppId
            if ($achs -and $achs.Count -gt 0) { $sourceLabel = "Achievement Watcher local cache" }
        }
        if (-not $achs) {
            Write-Host "[INFO] Fetching real Steam achievement names via keyless public Steam endpoint..." -ForegroundColor Cyan
            $achs = Try-GetKeylessSteamNames $SteamAppId
            if ($achs -and $achs.Count -gt 0) { $sourceLabel = "Public Keyless Steam API" }
        }

        $wg = if ($SaveFormat -eq "Goldberg" -or $SaveFormat -eq "Both") { 1 } else { 0 }
        $wgse = if ($SaveFormat -eq "GSE" -or $SaveFormat -eq "Both") { 1 } else { 0 }
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add("[Settings]")
        $lines.Add("SteamAppId = $SteamAppId")
        $lines.Add("IdOffset = 0")
        $lines.Add("WriteGoldberg = $wg")
        $lines.Add("WriteGSE = $wgse")
        $lines.Add("WriteCodex = 0")
        $lines.Add("DebugLog = 1")
        $lines.Add("")
        $lines.Add("[Map]")
        if ($achs -and $achs.Count -gt 0) {
            $i = 1
            foreach ($a in $achs) {
                $lines.Add("$i = $($a.name)")
                $i++
            }
            Write-Host "[OK] Loaded $($achs.Count) real Steam achievement names from $sourceLabel." -ForegroundColor Green
        } else {
            $lines.Add("1 = Achievement_1")
            Write-Host "[WARN] Offline or invalid AppID; fell back to Achievement_1 (AW will not show popup for fake names)." -ForegroundColor Yellow
        }
        [System.IO.File]::WriteAllLines((Join-Path $GameDir "uplay_ach_map.ini"), $lines, (New-Object System.Text.UTF8Encoding $false))
    }
}

# Locate proxy DLL if testing a configured folder
if (-not $targetDll) {
    $candidates = @("uplay_r1_loader64.dll","upc_r1_loader64.dll","uplay_r1_loader.dll","upc_r1_loader.dll","uplay_r2_loader64.dll","upc_r2_loader64.dll","uplay_r2_loader.dll","upc_r2_loader.dll")
    foreach ($c in $candidates) {
        $p = Join-Path $GameDir $c
        if (Test-Path -LiteralPath $p) { $targetDll = $p; break }
    }
    if (-not $targetDll) {
        Write-Host "[ERROR] No installed proxy DLL found in $GameDir" -ForegroundColor Red
        exit 1
    }
    $callMode = "SafeTest"
}

$iniPath = Join-Path $GameDir "uplay_ach_map.ini"
if (-not (Test-Path -LiteralPath $iniPath)) {
    Write-Host "[ERROR] uplay_ach_map.ini not found in $GameDir" -ForegroundColor Red
    Write-Host "        Run setup_game.ps1 on this folder first!" -ForegroundColor Yellow
    exit 1
}

# Parse INI settings and full [Map]
$iniLines = Get-Content -LiteralPath $iniPath
$inMap = $false
$mapDict = New-Object 'System.Collections.Generic.SortedDictionary[int, string]'
$commentDict = @{}
$lastComment = ""
$idOffset = 0
$cfgWriteGoldberg = $true
$cfgWriteGSE = $false

foreach ($ln in $iniLines) {
    $t = $ln.Trim()
    if ($t -eq "[Map]") { $inMap = $true; $lastComment = ""; continue }
    if ($t -match '^\[.+\]$') { $inMap = $false; continue }
    if (-not $inMap) {
        if ($t -match '^SteamAppId\s*=\s*(\d+)') { $SteamAppId = $Matches[1] }
        elseif ($t -match '^IdOffset\s*=\s*(-?\d+)') { $idOffset = [int]$Matches[1] }
        elseif ($t -match '^WriteGoldberg\s*=\s*(.+)$') { $cfgWriteGoldberg = ($Matches[1].Trim() -in @("1","true","True")) }
        elseif ($t -match '^WriteGSE\s*=\s*(.+)$') { $cfgWriteGSE = ($Matches[1].Trim() -in @("1","true","True")) }
    } else {
        if ($t.StartsWith(";")) { $lastComment = $t.TrimStart(";").Trim(); continue }
        if ($t -match '^(\d+)\s*=\s*(.+)$') {
            $idNum = [int]$Matches[1]
            $mapDict[$idNum] = $Matches[2].Trim()
            if ($lastComment) { $commentDict[$idNum] = $lastComment }
            $lastComment = ""
        }
    }
}

$targetJsonFile = if ($cfgWriteGoldberg) {
    Join-Path $env:APPDATA "Goldberg SteamEmu Saves\$SteamAppId\achievements.json"
} else {
    Join-Path $env:APPDATA "GSE Saves\$SteamAppId\achievements.json"
}

$hadJsonBefore = Test-Path -LiteralPath $targetJsonFile
$backupJson = if ($hadJsonBefore) { Get-Content -LiteralPath $targetJsonFile -Raw } else { $null }
$earnedSet = New-Object 'System.Collections.Generic.HashSet[string]'
if ($backupJson) {
    try {
        $parsed = $backupJson | ConvertFrom-Json
        foreach ($prop in $parsed.PSObject.Properties) {
            if ($prop.Value -and $prop.Value.earned -eq $true) {
                [void]$earnedSet.Add($prop.Name)
            }
        }
    } catch {}
}

# Smart auto-select first LOCKED achievement if user didn't specify -AchievementId
if ($AchievementId -lt 0) {
    $suggestedId = 1
    foreach ($k in $mapDict.Keys) {
        $apiKeyName = $mapDict[$k]
        $alreadyEarned = $earnedSet.Contains($apiKeyName)
        if (-not $alreadyEarned) {
            $suggestedId = [int]$k - $idOffset
            break
        }
    }

    $suggestedMapped = $suggestedId + $idOffset
    $suggestedName = if ($mapDict.ContainsKey($suggestedMapped)) { $mapDict[$suggestedMapped] } else { "Achievement_$suggestedMapped" }
    $suggestedHint = if ($commentDict.ContainsKey($suggestedMapped)) { " ($($commentDict[$suggestedMapped]))" } else { "" }

    Write-Host ""
    Write-Host "Suggested LOCKED achievement to test: #$suggestedId -> $suggestedName$suggestedHint" -ForegroundColor Green
    $userPick = (Read-Host "Press Enter to test #$suggestedId, or type another achievement number (e.g. 2, 3, 5)").Trim()
    if ($userPick -match '^\d+$') {
        $AchievementId = [int]$userPick
    } else {
        $AchievementId = $suggestedId
    }
}

$mappedId = $AchievementId + $idOffset
$achKey = if ($mapDict.ContainsKey($mappedId)) { $mapDict[$mappedId] } else { "Achievement_$mappedId" }

if ($earnedSet.Contains($achKey)) {
    Write-Host "[WARN] '$achKey' (#$AchievementId) is ALREADY unlocked in achievements.json!" -ForegroundColor Yellow
    Write-Host "       Achievement Watcher will NOT show a popup for an already-unlocked achievement." -ForegroundColor Yellow
    $resetAns = Read-Host "Temporarily remove ONLY '$achKey' from JSON so AW pops it (will be restored at end)? (Y/N)"
    if ($resetAns -match '^[Yy]') {
        try {
            $obj = $backupJson | ConvertFrom-Json
            $obj.PSObject.Properties.Remove($achKey)
            $newJson = $obj | ConvertTo-Json -Depth 4
            [System.IO.File]::WriteAllText($targetJsonFile, $newJson, (New-Object System.Text.UTF8Encoding $false))
            Start-Sleep -Milliseconds 700
        } catch {
            Write-Host "[WARN] Could not edit single entry; leaving JSON as-is." -ForegroundColor Yellow
        }
    }
}

$arch = Get-PeArchSimple $targetDll
Write-Host ""
Write-Host "Triggering test unlock:" -ForegroundColor Cyan
Write-Host "  DLL         : $targetDll ($arch)"
Write-Host "  Mode        : $callMode"
Write-Host "  SteamAppId  : $SteamAppId"
Write-Host "  Unlock ID   : $AchievementId -> $achKey"
Write-Host ""

if ($arch -eq "x86" -and [IntPtr]::Size -eq 8) {
    $ps32 = "$env:windir\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
    & $ps32 -ExecutionPolicy Bypass -File $PSCommandPath -InternalDllCall $targetDll -InternalMode $callMode -AchievementId $AchievementId
} else {
    $res = [UplayProxyNativeTester]::InvokeDll($targetDll, $callMode, [uint32]$AchievementId)
    Write-Host "[DLL CALL] $callMode($AchievementId) returned: $res" -ForegroundColor Green
}

$logPath = Join-Path $GameDir "uplay_ach_debug.log"
Write-Host ""
if (Test-Path -LiteralPath $logPath) {
    Write-Host "[OK] Debug log written:" -ForegroundColor Green
    Get-Content -LiteralPath $logPath | Select-Object -Last 3 | ForEach-Object { Write-Host "     $_" -ForegroundColor Gray }
} else {
    Write-Host "[FAIL] Debug log was NOT created!" -ForegroundColor Red
}

if (Test-Path -LiteralPath $targetJsonFile) {
    Write-Host "[OK] Achievements JSON updated: $targetJsonFile" -ForegroundColor Green
} else {
    Write-Host "[WARN] Achievements JSON not found at $targetJsonFile" -ForegroundColor Yellow
}

Write-Host ""
Write-Host ">>> Watch your screen now! Achievement Watcher should pop the notification within 1-3 seconds! <<<" -ForegroundColor Magenta

if (-not $KeepTestUnlock) {
    Write-Host ""
    $cleanAns = Read-Host "Revert this test unlock (restoring your exact previous achievements)? (Y/N)"
    if ($cleanAns -match '^[Yy]') {
        if ($hadJsonBefore -and $backupJson) {
            [System.IO.File]::WriteAllText($targetJsonFile, $backupJson, (New-Object System.Text.UTF8Encoding $false))
            Write-Host "[OK] Restored your exact previous achievements.json (your real unlocks are safe)." -ForegroundColor Green
        } elseif (Test-Path -LiteralPath $targetJsonFile) {
            Remove-Item -LiteralPath $targetJsonFile -Force
            Write-Host "[OK] Removed test achievements.json." -ForegroundColor Green
        }
        if ($sandboxCreated -and (Test-Path -LiteralPath $GameDir)) {
            Remove-Item -LiteralPath $GameDir -Recurse -Force
            Write-Host "[OK] Removed temporary sandbox folder." -ForegroundColor Green
        }
    }
}
