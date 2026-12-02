param(
    [string]$GameDir,
    [string]$SteamAppId,
    [string]$SteamApiKey,
    [ValidateSet("Goldberg", "GSE", "Both")]
    [string]$SaveFormat = "Goldberg",
    [switch]$Uninstall,
    [switch]$NonInteractive
)

$ErrorActionPreference = "Stop"

function Get-PeInfo {
    param([string]$FilePath)
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $info = [PSCustomObject]@{ Arch = "UNKNOWN"; Exports = @() }
    if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return $info }
    $peOff = [BitConverter]::ToInt32($bytes, 0x3C)
    if ($peOff -lt 0 -or ($peOff + 24) -ge $bytes.Length) { return $info }

    $machine = [BitConverter]::ToUInt16($bytes, $peOff + 4)
    $numSec  = [BitConverter]::ToUInt16($bytes, $peOff + 6)
    $optSize = [BitConverter]::ToUInt16($bytes, $peOff + 20)
    $optOff  = $peOff + 24
    $magic   = [BitConverter]::ToUInt16($bytes, $optOff)
    $is64    = ($magic -eq 0x20B)

    if ($machine -eq 0x8664) { $info.Arch = "x64" }
    elseif ($machine -eq 0x014C) { $info.Arch = "x86" }
    else { return $info }

    $ddOff = $optOff + $(if ($is64) { 112 } else { 96 })
    if (($ddOff + 8) -ge $bytes.Length) { return $info }
    $expRva = [BitConverter]::ToUInt32($bytes, $ddOff)
    if ($expRva -eq 0) { return $info }

    $secOff = $optOff + $optSize
    $sections = @()
    for ($i = 0; $i -lt $numSec; $i++) {
        $s = $secOff + ($i * 40)
        $vsize = [BitConverter]::ToUInt32($bytes, $s + 8)
        $vaddr = [BitConverter]::ToUInt32($bytes, $s + 12)
        $rsize = [BitConverter]::ToUInt32($bytes, $s + 16)
        $rptr  = [BitConverter]::ToUInt32($bytes, $s + 20)
        $span  = [Math]::Max($vsize, $rsize)
        $sections += [PSCustomObject]@{ VA = $vaddr; End = ($vaddr + $span); Raw = $rptr }
    }

    function RvaToOff([uint32]$rva) {
        foreach ($sec in $sections) {
            if ($rva -ge $sec.VA -and $rva -lt $sec.End) {
                return [int]($sec.Raw + ($rva - $sec.VA))
            }
        }
        return -1
    }

    $expOff = RvaToOff $expRva
    if ($expOff -lt 0 -or ($expOff + 40) -ge $bytes.Length) { return $info }
    $numNames  = [BitConverter]::ToUInt32($bytes, $expOff + 24)
    $addrNames = [BitConverter]::ToUInt32($bytes, $expOff + 32)
    $namesOff  = RvaToOff $addrNames
    if ($namesOff -lt 0) { return $info }

    $list = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $numNames; $i++) {
        $pos = $namesOff + ($i * 4)
        if (($pos + 4) -gt $bytes.Length) { break }
        $nrva = [BitConverter]::ToUInt32($bytes, $pos)
        $noff = RvaToOff $nrva
        if ($noff -lt 0 -or $noff -ge $bytes.Length) { continue }
        $end = $noff
        while ($end -lt $bytes.Length -and $bytes[$end] -ne 0) { $end++ }
        $list.Add([System.Text.Encoding]::ASCII.GetString($bytes, $noff, $end - $noff))
    }
    $info.Exports = $list.ToArray()
    return $info
}

function Find-Gpp {
    param([string]$Arch)
    $paths = if ($Arch -eq "x64") {
        @("C:\msys64\ucrt64\bin\g++.exe", "C:\msys64\mingw64\bin\g++.exe", "C:\mingw64\bin\g++.exe", "C:\WinLibs\mingw64\bin\g++.exe", "C:\w64devkit\bin\g++.exe")
    } else {
        @("C:\msys64\mingw32\bin\g++.exe", "C:\mingw32\bin\g++.exe", "C:\WinLibs\mingw32\bin\g++.exe", "C:\MinGW\bin\g++.exe")
    }
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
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

function Try-GetSchemaFromAwCache {
    param([string]$AppId)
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

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Universal Ubisoft Auto-Achievements Installer (R1 + R2)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if (-not $GameDir) {
    $GameDir = (Read-Host "Enter game folder path (where uplay/upc_r1 or r2 loader DLL is located)").Trim('"').Trim()
}

if (-not (Test-Path -LiteralPath $GameDir -PathType Container)) {
    Write-Host "[ERROR] Folder not found: $GameDir" -ForegroundColor Red
    exit 1
}

$candidateNames = @(
    "uplay_r1_loader64.dll",
    "upc_r1_loader64.dll",
    "uplay_r1_loader.dll",
    "upc_r1_loader.dll",
    "uplay_r2_loader64.dll",
    "upc_r2_loader64.dll",
    "uplay_r2_loader.dll",
    "upc_r2_loader.dll"
)

$foundDlls = @()
foreach ($name in $candidateNames) {
    $full = Join-Path $GameDir $name
    if (Test-Path -LiteralPath $full -PathType Leaf) {
        $foundDlls += $full
    }
}

if ($foundDlls.Count -eq 0) {
    Write-Host "[ERROR] No Ubisoft R1 or R2 loader DLL found in: $GameDir" -ForegroundColor Red
    Write-Host "Expected one of: $($candidateNames -join ', ')" -ForegroundColor Yellow
    exit 1
}

# Handle Uninstall mode
if ($Uninstall) {
    foreach ($dll in $foundDlls) {
        $pe = Get-PeInfo $dll
        $isOurs = $pe.Exports -contains "UPLAY_PROXY_IsUniversalBridge"
        $isR2 = ((Split-Path $dll -Leaf) -match '_r2_') -or (($pe.Exports | Where-Object { $_ -like 'UPC_*' }).Count -gt 0)
        $protoTag = if ($isR2) { "r2" } else { "r1" }
        $archBits = if ($pe.Arch -eq "x64") { "64" } else { "32" }
        $origName = "uplay_${protoTag}_orig${archBits}.dll"
        $origPath = Join-Path $GameDir $origName
        if ($isOurs -and (Test-Path -LiteralPath $origPath)) {
            Remove-Item -LiteralPath $dll -Force
            Rename-Item -LiteralPath $origPath -NewName (Split-Path $dll -Leaf)
            Write-Host "[RESTORED] $(Split-Path $dll -Leaf) ($protoTag $($pe.Arch))" -ForegroundColor Green
        } else {
            Write-Host "[SKIP] $(Split-Path $dll -Leaf) is not our proxy or backup ($origName) is missing." -ForegroundColor Yellow
        }
    }
    foreach ($extra in @("uplay_ach_map.ini", "uplay_ach_debug.log")) {
        $p = Join-Path $GameDir $extra
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
    }
    Write-Host "Uninstall complete." -ForegroundColor Green
    exit 0
}

# Pick target DLL if multiple found
$targetDll = $foundDlls[0]
if ($foundDlls.Count -gt 1 -and -not $NonInteractive) {
    Write-Host "Multiple Ubisoft loader DLLs detected:" -ForegroundColor Yellow
    for ($i = 0; $i -lt $foundDlls.Count; $i++) {
        $pInfo = Get-PeInfo $foundDlls[$i]
        Write-Host "  [$($i+1)] $(Split-Path $foundDlls[$i] -Leaf) ($($pInfo.Arch), $($pInfo.Exports.Count) exports)"
    }
    $choice = Read-Host "Select number (1-$($foundDlls.Count))"
    $idx = [int]$choice - 1
    if ($idx -lt 0 -or $idx -ge $foundDlls.Count) {
        Write-Host "[ERROR] Invalid selection." -ForegroundColor Red
        exit 1
    }
    $targetDll = $foundDlls[$idx]
}

$targetName = Split-Path $targetDll -Leaf
$targetPe = Get-PeInfo $targetDll
$arch = $targetPe.Arch
if ($arch -eq "UNKNOWN") {
    Write-Host "[ERROR] Could not detect 32-bit/64-bit architecture of $targetName." -ForegroundColor Red
    exit 1
}

$isAlreadyOurs = $targetPe.Exports -contains "UPLAY_PROXY_IsUniversalBridge"
$isR2 = ($targetName -match '_r2_') -or (($targetPe.Exports | Where-Object { $_ -like 'UPC_*' }).Count -gt 0)
$proto = if ($isR2) { "r2" } else { "r1" }
$bits  = if ($arch -eq "x64") { "64" } else { "32" }

$proxyFile = "uplay_${proto}_proxy${bits}.dll"
$origName  = "uplay_${proto}_orig${bits}.dll"
$proxySrc  = Join-Path (Join-Path $PSScriptRoot "dist") $proxyFile

if (-not (Test-Path -LiteralPath $proxySrc)) {
    Write-Host "[ERROR] Built proxy DLL not found: $proxySrc" -ForegroundColor Red
    Write-Host "Run build_mingw.bat first to compile all 4 proxy DLLs!" -ForegroundColor Yellow
    exit 1
}

Write-Host "Detected DLL : $targetName (Uplay $($proto.ToUpper()) / $arch / $($targetPe.Exports.Count) exports)" -ForegroundColor Green

# Export completeness check (auto-rebuild if game has newer/extra exports)
$origCheckPath = if ($isAlreadyOurs -and (Test-Path -LiteralPath (Join-Path $GameDir $origName))) {
    Join-Path $GameDir $origName
} else {
    $targetDll
}
$origExports = (Get-PeInfo $origCheckPath).Exports
$proxyExports = (Get-PeInfo $proxySrc).Exports
$missingExports = @($origExports | Where-Object { $proxyExports -notcontains $_ })

$customBuiltProxy = $null
if ($missingExports.Count -gt 0) {
    Write-Host "[INFO] Original DLL has $($missingExports.Count) extra export(s) not in default proxy:" -ForegroundColor Yellow
    Write-Host "       $($missingExports -join ', ')" -ForegroundColor Yellow
    $gpp = Find-Gpp $arch
    if ($gpp) {
        Write-Host "[AUTO] Rebuilding custom tailored proxy with exact exports using $gpp..." -ForegroundColor Cyan
        $hooked = if ($isR2) { @("UPC_AchievementUnlock") } else { @("UPLAY_ACH_EarnAchievement", "UPLAY_ACH_Write", "UPLAY_WIN_SetActionsCompleted") }
        $origBase = "uplay_${proto}_orig${bits}"
        $defLines = [System.Collections.Generic.List[string]]::new()
        $defLines.Add("EXPORTS")
        foreach ($fn in ($origExports | Sort-Object -Unique)) {
            if ($hooked -contains $fn) { $defLines.Add("    $fn") }
            else { $defLines.Add("    $fn = $origBase.$fn") }
        }
        $defLines.Add("    UPLAY_PROXY_IsUniversalBridge")
        $defLines.Add("    UPLAY_PROXY_TestUnlock")
        $tmpDef = Join-Path $env:TEMP "custom_${proto}_${bits}.def"
        $tmpDll = Join-Path $env:TEMP "custom_${proto}_${bits}.dll"
        [System.IO.File]::WriteAllLines($tmpDef, $defLines, (New-Object System.Text.UTF8Encoding $false))
        $srcCpp = Join-Path (Join-Path $PSScriptRoot "src") "uplay_${proto}_proxy.cpp"
        $oldPath = $env:PATH
        $env:PATH = "$(Split-Path $gpp -Parent);$oldPath"
        $argsList = @("-shared", "-O2", "-static", "-static-libgcc", "-static-libstdc++", $srcCpp, $tmpDef, "-o", $tmpDll, "-lshell32", "-lole32")
        if ($arch -eq "x86") { $argsList = @("-m32") + $argsList + @("-Wl,--enable-stdcall-fixup") }
        & $gpp @argsList
        $env:PATH = $oldPath
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmpDll)) {
            $customBuiltProxy = $tmpDll
            $proxySrc = $tmpDll
            Write-Host "[OK] Tailored proxy compiled cleanly with 100% export coverage!" -ForegroundColor Green
        } else {
            Write-Host "[WARN] Auto-rebuild failed; falling back to default proxy." -ForegroundColor Yellow
        }
    } else {
        Write-Host "[WARN] Compiler not found for auto-rebuild; proceeding with default proxy." -ForegroundColor Yellow
    }
}

# Ask for Steam AppID
if (-not $SteamAppId) {
    Write-Host ""
    Write-Host "Common Ubisoft Steam AppIDs:" -ForegroundColor Gray
    Write-Host "  [R1] FC3: 220240 | FC4: 298110 | FC5: 552520 | FC Primal: 371660 | Watch Dogs: 243470" -ForegroundColor Gray
    Write-Host "  [R1] AC Black Flag: 242050 | AC Unity: 289650 | AC Syndicate: 368500" -ForegroundColor Gray
    Write-Host "  [R2] AC Origins: 582160 | AC Odyssey: 812140 | AC Valhalla: 2208920 | FC6: 2369390 | WD2: 447040" -ForegroundColor Gray
    $SteamAppId = (Read-Host "Enter Steam AppID for this game").Trim()
}

if (-not ($SteamAppId -match '^\d+$')) {
    Write-Host "[ERROR] SteamAppId must be numeric (e.g., 552520)." -ForegroundColor Red
    exit 1
}

# Auto-load Steam Web API Key from local file or Achievement Watcher config
$keyFile = Join-Path $PSScriptRoot "steam_api_key.txt"
if (-not $SteamApiKey -and (Test-Path -LiteralPath $keyFile)) {
    $SteamApiKey = (Get-Content -LiteralPath $keyFile -Raw).Trim()
}
if (-not $SteamApiKey) {
    $awKey = Try-GetSteamApiKeyFromAw
    if ($awKey) {
        $SteamApiKey = $awKey
        Write-Host "[OK] Auto-detected Steam Web API Key from Achievement Watcher config!" -ForegroundColor Green
    }
}
if (-not $SteamApiKey -and -not $NonInteractive) {
    $SteamApiKey = (Read-Host "Enter Steam Web API Key (or press Enter to try AW local cache / public Steam)").Trim()
    if ($SteamApiKey) {
        $saveAns = Read-Host "Save API key locally in steam_api_key.txt for future games? (Y/N)"
        if ($saveAns -match '^[Yy]') {
            [System.IO.File]::WriteAllText($keyFile, $SteamApiKey, (New-Object System.Text.UTF8Encoding $false))
        }
    }
}

# Install proxy DLL safely
$origDest = Join-Path $GameDir $origName
if ($isAlreadyOurs) {
    Write-Host "[INFO] $targetName is already our proxy. Updating DLL without touching $origName..." -ForegroundColor Yellow
    Copy-Item -LiteralPath $proxySrc -Destination $targetDll -Force
} else {
    if (Test-Path -LiteralPath $origDest) {
        Write-Host "[WARN] $origName already exists. Leaving existing backup intact and updating $targetName." -ForegroundColor Yellow
    } else {
        Rename-Item -LiteralPath $targetDll -NewName $origName
        Write-Host "[OK] Renamed original $targetName -> $origName" -ForegroundColor Green
    }
    Copy-Item -LiteralPath $proxySrc -Destination $targetDll -Force
    Write-Host "[OK] Installed $proxyFile as $targetName" -ForegroundColor Green
}

if ($customBuiltProxy -and (Test-Path -LiteralPath $customBuiltProxy)) {
    Remove-Item -LiteralPath $customBuiltProxy -Force -ErrorAction SilentlyContinue
}

# Build uplay_ach_map.ini
$writeGoldberg = if ($SaveFormat -eq "Goldberg" -or $SaveFormat -eq "Both") { 1 } else { 0 }
$writeGSE      = if ($SaveFormat -eq "GSE" -or $SaveFormat -eq "Both") { 1 } else { 0 }

$outLines = [System.Collections.Generic.List[string]]::new()
$outLines.Add("[Settings]")
$outLines.Add("SteamAppId = $SteamAppId")
$outLines.Add("IdOffset = 0")
$outLines.Add("WriteGoldberg = $writeGoldberg")
$outLines.Add("WriteGSE = $writeGSE")
$outLines.Add("WriteCodex = 0")
$outLines.Add("CustomJsonDir =")
$outLines.Add("DebugLog = 1")
$outLines.Add("")
$outLines.Add("[Map]")

$fetchedCount = 0
if ($SteamApiKey) {
    $url = "https://api.steampowered.com/ISteamUserStats/GetSchemaForGame/v2/?key=$SteamApiKey&appid=$SteamAppId"
    Write-Host "Fetching Steam achievement schema for AppID $SteamAppId..." -ForegroundColor Cyan
    try {
        $resp = Invoke-RestMethod -Uri $url -Method Get
        $achs = $resp.game.availableGameStats.achievements
        if ($achs -and $achs.Count -gt 0) {
            $i = 1
            foreach ($a in $achs) {
                $disp = if ($a.displayName) { $a.displayName } else { $a.name }
                $desc = if ($a.description) { $a.description } else { "" }
                $outLines.Add("; $i - $disp : $desc")
                $outLines.Add("$i = $($a.name)")
                $i++
            }
            $fetchedCount = $achs.Count
            Write-Host "[OK] Fetched $fetchedCount achievements from Steam Web API." -ForegroundColor Green
        }
    } catch {
        Write-Host "[WARN] Steam API fetch failed: $_" -ForegroundColor Yellow
    }
}

if ($fetchedCount -eq 0) {
    $cached = Try-GetSchemaFromAwCache $SteamAppId
    if ($cached -and $cached.Count -gt 0) {
        $i = 1
        foreach ($a in $cached) {
            $disp = if ($a.displayName) { $a.displayName } else { $a.name }
            $desc = if ($a.description) { $a.description } else { "" }
            $outLines.Add("; $i - $disp : $desc")
            $outLines.Add("$i = $($a.name)")
            $i++
        }
        $fetchedCount = $cached.Count
        Write-Host "[OK] Loaded $fetchedCount achievements from Achievement Watcher local cache!" -ForegroundColor Green
    }
}

if ($fetchedCount -eq 0) {
    try {
        $pubUrl = "https://api.steampowered.com/ISteamUserStats/GetGlobalAchievementPercentagesForApp/v2/?gameid=$SteamAppId"
        $pubResp = Invoke-RestMethod -Uri $pubUrl -Method Get
        $pubAchs = $pubResp.achievementpercentages.achievements
        if ($pubAchs -and $pubAchs.Count -gt 0) {
            $i = 1
            foreach ($a in $pubAchs) {
                $outLines.Add("$i = $($a.name)")
                $i++
            }
            $fetchedCount = $pubAchs.Count
            Write-Host "[OK] Loaded $fetchedCount achievement API names from public keyless Steam endpoint." -ForegroundColor Green
        }
    } catch {}
}

if ($fetchedCount -eq 0) {
    for ($i = 1; $i -le 50; $i++) {
        $outLines.Add("$i = Achievement_$i")
    }
    Write-Host "[WARN] No Steam API Key and no AW local cache found for AppID $SteamAppId." -ForegroundColor Yellow
    Write-Host "       Re-run setup_game.ps1 with a Steam API Key so Achievement Watcher recognizes real names!" -ForegroundColor Yellow
}

$outLines.Add("")
$outLines.Add("[ActionMap]")

$iniPath = Join-Path $GameDir "uplay_ach_map.ini"
[System.IO.File]::WriteAllLines($iniPath, $outLines, (New-Object System.Text.UTF8Encoding $false))
Write-Host "[OK] Saved $iniPath" -ForegroundColor Green
Write-Host ""
Write-Host "Setup complete! You can test notifications right now with:" -ForegroundColor Cyan
Write-Host "  powershell -ExecutionPolicy Bypass -File .\test_notification.ps1 -GameDir `"$GameDir`"" -ForegroundColor White
