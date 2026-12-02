Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = "Stop"

trap {
    try {
        [System.Windows.Forms.MessageBox]::Show(
            "Startup/Runtime Error:`r`n$($_.Exception.Message)`r`n`r`nAt: $($_.InvocationInfo.PositionMessage)",
            "Universal Ubisoft Proxy - Error",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    } catch {}
    exit 1
}


# ---------------------------------------------------------------------------
# Native PE / Win32 Interop Helper
# ---------------------------------------------------------------------------
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class UbisoftGuiNative {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr LoadLibraryW(string lpFileName);

    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
    public static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool FreeLibrary(IntPtr hModule);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int FnTestUnlock(uint achId);

    public static int InvokeSafeTest(string dllPath, uint achId) {
        IntPtr h = LoadLibraryW(dllPath);
        if (h == IntPtr.Zero) {
            throw new Exception("LoadLibraryW failed for " + dllPath + " (Win32 Error=" + Marshal.GetLastWin32Error() + ")");
        }
        try {
            IntPtr p = GetProcAddress(h, "UPLAY_PROXY_TestUnlock");
            if (p == IntPtr.Zero) throw new Exception("UPLAY_PROXY_TestUnlock not exported.");
            var fn = (FnTestUnlock)Marshal.GetDelegateForFunctionPointer(p, typeof(FnTestUnlock));
            return fn(achId);
        } finally {
            FreeLibrary(h);
        }
    }

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    public static void HideConsole() {
        IntPtr h = GetConsoleWindow();
        if (h != IntPtr.Zero) ShowWindow(h, 0);
    }
}
"@

$ScriptRoot = $PSScriptRoot
if (-not $ScriptRoot) { $ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Definition }

$KnownGames = @(
    [PSCustomObject]@{ Label = "Custom AppID (Enter manually)"; AppId = ""; Proto = "AUTO" },
    [PSCustomObject]@{ Label = "Far Cry 3 (R1 x86)"; AppId = "220240"; Proto = "R1" },
    [PSCustomObject]@{ Label = "Far Cry 4 (R1 x64)"; AppId = "298110"; Proto = "R1" },
    [PSCustomObject]@{ Label = "Far Cry 5 (R1 x64)"; AppId = "552520"; Proto = "R1" },
    [PSCustomObject]@{ Label = "Far Cry Primal (R1 x64)"; AppId = "371660"; Proto = "R1" },
    [PSCustomObject]@{ Label = "Far Cry 6 (R2 x64)"; AppId = "2369390"; Proto = "R2" },
    [PSCustomObject]@{ Label = "Watch Dogs (R1 x64)"; AppId = "243470"; Proto = "R1" },
    [PSCustomObject]@{ Label = "Watch Dogs 2 (R2 x64)"; AppId = "447040"; Proto = "R2" },
    [PSCustomObject]@{ Label = "Watch Dogs: Legion (R2 x64)"; AppId = "2239550"; Proto = "R2" },
    [PSCustomObject]@{ Label = "AC IV: Black Flag (R1 x86)"; AppId = "242050"; Proto = "R1" },
    [PSCustomObject]@{ Label = "AC Unity (R1 x64)"; AppId = "289650"; Proto = "R1" },
    [PSCustomObject]@{ Label = "AC Syndicate (R1 x64)"; AppId = "368500"; Proto = "R1" },
    [PSCustomObject]@{ Label = "AC Origins (R2 x64)"; AppId = "582160"; Proto = "R2" },
    [PSCustomObject]@{ Label = "AC Odyssey (R2 x64)"; AppId = "812140"; Proto = "R2" },
    [PSCustomObject]@{ Label = "AC Valhalla (R2 x64)"; AppId = "2208920"; Proto = "R2" },
    [PSCustomObject]@{ Label = "AC Mirage (R2 x64)"; AppId = "3035570"; Proto = "R2" },
    [PSCustomObject]@{ Label = "Ghost Recon Wildlands (R2 x64)"; AppId = "460930"; Proto = "R2" },
    [PSCustomObject]@{ Label = "Ghost Recon Breakpoint (R2 x64)"; AppId = "2231380"; Proto = "R2" }
)

function Get-PeInfoGui {
    param([string]$FilePath)
    $info = [PSCustomObject]@{ Arch = "UNKNOWN"; Exports = @() }
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $info }
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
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

    function RvaLocal([uint32]$rva) {
        foreach ($sec in $sections) {
            if ($rva -ge $sec.VA -and $rva -lt $sec.End) {
                return [int]($sec.Raw + ($rva - $sec.VA))
            }
        }
        return -1
    }

    $expOff = RvaLocal $expRva
    if ($expOff -lt 0 -or ($expOff + 40) -ge $bytes.Length) { return $info }
    $numNames  = [BitConverter]::ToUInt32($bytes, $expOff + 24)
    $addrNames = [BitConverter]::ToUInt32($bytes, $expOff + 32)
    $namesOff  = RvaLocal $addrNames
    if ($namesOff -lt 0) { return $info }

    $list = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $numNames; $i++) {
        $pos = $namesOff + ($i * 4)
        if (($pos + 4) -gt $bytes.Length) { break }
        $nrva = [BitConverter]::ToUInt32($bytes, $pos)
        $noff = RvaLocal $nrva
        if ($noff -lt 0 -or $noff -ge $bytes.Length) { continue }
        $end = $noff
        while ($end -lt $bytes.Length -and $bytes[$end] -ne 0) { $end++ }
        $list.Add([System.Text.Encoding]::ASCII.GetString($bytes, $noff, $end - $noff))
    }
    $info.Exports = $list.ToArray()
    return $info
}

# ---------------------------------------------------------------------------
# Main Window Setup (Dark Slate Theme)
# ---------------------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = "Universal Ubisoft Achievements Proxy (R1 + R2)"
$form.Size = New-Object System.Drawing.Size(760, 610)
$form.MinimumSize = New-Object System.Drawing.Size(720, 560)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(24, 27, 32)
$form.ForeColor = [System.Drawing.Color]::FromArgb(230, 234, 240)
$form.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)

$bgCard   = [System.Drawing.Color]::FromArgb(34, 38, 46)
$bgInput  = [System.Drawing.Color]::FromArgb(20, 23, 28)
$accentB  = [System.Drawing.Color]::FromArgb(59, 130, 246)
$accentG  = [System.Drawing.Color]::FromArgb(22, 163, 74)
$accentR  = [System.Drawing.Color]::FromArgb(220, 38, 38)
$accentP  = [System.Drawing.Color]::FromArgb(124, 58, 237)
$mutedFg  = [System.Drawing.Color]::FromArgb(156, 163, 175)

function Append-Console([string]$Text, [System.Drawing.Color]$Color = [System.Drawing.Color]::FromArgb(210, 216, 224)) {
    if ($txtConsole.IsDisposed) { return }
    $ts = Get-Date -Format "HH:mm:ss"
    $txtConsole.SelectionStart = $txtConsole.TextLength
    $txtConsole.SelectionLength = 0
    $txtConsole.SelectionColor = $Color
    $txtConsole.AppendText("[$ts] $Text`r`n")
    $txtConsole.ScrollToCaret()
}

function Create-Card([int]$x, [int]$y, [int]$w, [int]$h, [string]$title) {
    $pnl = New-Object System.Windows.Forms.Panel
    $pnl.Location = [System.Drawing.Point]::new($x, $y)
    $pnl.Size = [System.Drawing.Size]::new($w, $h)
    $pnl.BackColor = $bgCard
    $pnl.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $title.ToUpper()
    $lbl.Location = [System.Drawing.Point]::new(12, 8)
    $lbl.Size = [System.Drawing.Size]::new(($w - 24), 20)
    $lbl.Font = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Bold)
    $lbl.ForeColor = [System.Drawing.Color]::FromArgb(129, 161, 248)
    $pnl.Controls.Add($lbl)
    return $pnl
}

function Create-ActionButton([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [System.Drawing.Color]$bg) {
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = $text
    $btn.Location = New-Object System.Drawing.Point($x, $y)
    $btn.Size = New-Object System.Drawing.Size($w, $h)
    $btn.BackColor = $bg
    $btn.ForeColor = [System.Drawing.Color]::White
    $btn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btn.FlatAppearance.BorderSize = 0
    $btn.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $btn.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $btn
}

# Header
$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = "Universal Ubisoft Achievements Proxy"
$lblTitle.Location = New-Object System.Drawing.Point(16, 12)
$lblTitle.Size = New-Object System.Drawing.Size(440, 26)
$lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = "Automatic Goldberg / GSE achievement bridge for Uplay R1 & R2 (x86 & x64) + Achievement Watcher"
$lblSub.Location = New-Object System.Drawing.Point(18, 38)
$lblSub.Size = New-Object System.Drawing.Size(710, 20)
$lblSub.ForeColor = $mutedFg
$form.Controls.Add($lblSub)

# Card 1: Game Folder & Detection
$cardGame = Create-Card 16 66 712 104 "1. Game Folder & Detection"
$form.Controls.Add($cardGame)

$txtGameDir = New-Object System.Windows.Forms.TextBox
$txtGameDir.Location = New-Object System.Drawing.Point(12, 34)
$txtGameDir.Size = New-Object System.Drawing.Size(582, 26)
$txtGameDir.BackColor = $bgInput
$txtGameDir.ForeColor = [System.Drawing.Color]::White
$txtGameDir.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$cardGame.Controls.Add($txtGameDir)

$btnBrowse = Create-ActionButton "Browse..." 602 33 98 28 ([System.Drawing.Color]::FromArgb(55, 65, 81))
$cardGame.Controls.Add($btnBrowse)

$lblDetect = New-Object System.Windows.Forms.Label
$lblDetect.Text = "Detected DLL: None selected (choose folder containing uplay/upc_r1 or r2 loader DLL)"
$lblDetect.Location = New-Object System.Drawing.Point(12, 68)
$lblDetect.Size = New-Object System.Drawing.Size(688, 24)
$lblDetect.ForeColor = $mutedFg
$cardGame.Controls.Add($lblDetect)

# Card 2: Game Preset, Steam AppID & Save Options
$cardCfg = Create-Card 16 180 712 138 "2. Game Identity & Output Options"
$form.Controls.Add($cardCfg)

$lblPreset = New-Object System.Windows.Forms.Label
$lblPreset.Text = "Game Preset:"
$lblPreset.Location = New-Object System.Drawing.Point(12, 36)
$lblPreset.Size = New-Object System.Drawing.Size(100, 22)
$lblPreset.ForeColor = $mutedFg
$cardCfg.Controls.Add($lblPreset)

$cmbPreset = New-Object System.Windows.Forms.ComboBox
$cmbPreset.Location = New-Object System.Drawing.Point(116, 33)
$cmbPreset.Size = New-Object System.Drawing.Size(270, 26)
$cmbPreset.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cmbPreset.BackColor = $bgInput
$cmbPreset.ForeColor = [System.Drawing.Color]::White
foreach ($g in $KnownGames) { [void]$cmbPreset.Items.Add($g.Label) }
$cmbPreset.SelectedIndex = 0
$cardCfg.Controls.Add($cmbPreset)

$lblAppId = New-Object System.Windows.Forms.Label
$lblAppId.Text = "Steam AppID:"
$lblAppId.Location = New-Object System.Drawing.Point(404, 36)
$lblAppId.Size = New-Object System.Drawing.Size(92, 22)
$lblAppId.ForeColor = $mutedFg
$cardCfg.Controls.Add($lblAppId)

$txtAppId = New-Object System.Windows.Forms.TextBox
$txtAppId.Location = New-Object System.Drawing.Point(498, 34)
$txtAppId.Size = New-Object System.Drawing.Size(96, 26)
$txtAppId.BackColor = $bgInput
$txtAppId.ForeColor = [System.Drawing.Color]::White
$txtAppId.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$cardCfg.Controls.Add($txtAppId)

$lblOffset = New-Object System.Windows.Forms.Label
$lblOffset.Text = "ID Offset:"
$lblOffset.Location = New-Object System.Drawing.Point(604, 36)
$lblOffset.Size = New-Object System.Drawing.Size(60, 22)
$lblOffset.ForeColor = $mutedFg
$cardCfg.Controls.Add($lblOffset)

$numOffset = New-Object System.Windows.Forms.NumericUpDown
$numOffset.Location = New-Object System.Drawing.Point(664, 34)
$numOffset.Size = New-Object System.Drawing.Size(36, 26)
$numOffset.Minimum = -5
$numOffset.Maximum = 5
$numOffset.Value = 0
$numOffset.BackColor = $bgInput
$numOffset.ForeColor = [System.Drawing.Color]::White
$cardCfg.Controls.Add($numOffset)

$lblApi = New-Object System.Windows.Forms.Label
$lblApi.Text = "Steam API Key:"
$lblApi.Location = New-Object System.Drawing.Point(12, 72)
$lblApi.Size = New-Object System.Drawing.Size(102, 22)
$lblApi.ForeColor = $mutedFg
$cardCfg.Controls.Add($lblApi)

$txtApiKey = New-Object System.Windows.Forms.TextBox
$txtApiKey.Location = New-Object System.Drawing.Point(116, 70)
$txtApiKey.Size = New-Object System.Drawing.Size(270, 26)
$txtApiKey.BackColor = $bgInput
$txtApiKey.ForeColor = [System.Drawing.Color]::White
$txtApiKey.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$txtApiKey.UseSystemPasswordChar = $true
$cardCfg.Controls.Add($txtApiKey)

$chkShowKey = New-Object System.Windows.Forms.CheckBox
$chkShowKey.Text = "Show"
$chkShowKey.Location = New-Object System.Drawing.Point(392, 72)
$chkShowKey.Size = New-Object System.Drawing.Size(62, 24)
$chkShowKey.ForeColor = $mutedFg
$cardCfg.Controls.Add($chkShowKey)

$chkGoldberg = New-Object System.Windows.Forms.CheckBox
$chkGoldberg.Text = "Goldberg"
$chkGoldberg.Location = New-Object System.Drawing.Point(462, 72)
$chkGoldberg.Size = New-Object System.Drawing.Size(92, 24)
$chkGoldberg.Checked = $true
$cardCfg.Controls.Add($chkGoldberg)

$chkGSE = New-Object System.Windows.Forms.CheckBox
$chkGSE.Text = "GSE Saves"
$chkGSE.Location = New-Object System.Drawing.Point(558, 72)
$chkGSE.Size = New-Object System.Drawing.Size(96, 24)
$chkGSE.Checked = $false
$cardCfg.Controls.Add($chkGSE)

$chkSaveKey = New-Object System.Windows.Forms.CheckBox
$chkSaveKey.Text = "Remember API key locally"
$chkSaveKey.Location = New-Object System.Drawing.Point(116, 103)
$chkSaveKey.Size = New-Object System.Drawing.Size(220, 24)
$chkSaveKey.ForeColor = $mutedFg
$cardCfg.Controls.Add($chkSaveKey)

$lblTestAch = New-Object System.Windows.Forms.Label
$lblTestAch.Text = "Test Ach #:"
$lblTestAch.Location = New-Object System.Drawing.Point(462, 105)
$lblTestAch.Size = New-Object System.Drawing.Size(76, 22)
$lblTestAch.ForeColor = $mutedFg
$cardCfg.Controls.Add($lblTestAch)

$numTestAch = New-Object System.Windows.Forms.NumericUpDown
$numTestAch.Location = New-Object System.Drawing.Point(540, 103)
$numTestAch.Size = New-Object System.Drawing.Size(64, 26)
$numTestAch.Minimum = 0
$numTestAch.Maximum = 500
$numTestAch.Value = 1
$numTestAch.BackColor = $bgInput
$numTestAch.ForeColor = [System.Drawing.Color]::White
$cardCfg.Controls.Add($numTestAch)

# Card 3: Actions
$cardAct = Create-Card 16 328 712 68 "3. Actions"
$form.Controls.Add($cardAct)

$btnInstall   = Create-ActionButton "Install / Update" 12 31 158 28 $accentG
$btnTestPop   = Create-ActionButton "Test Notification" 178 31 158 28 $accentP
$btnOpenLog   = Create-ActionButton "Open Debug Log" 344 31 124 28 $accentB
$btnUninstall = Create-ActionButton "Uninstall" 476 31 104 28 $accentR
$btnBuildDlls = Create-ActionButton "Build DLLs" 588 31 112 28 ([System.Drawing.Color]::FromArgb(75, 85, 99))

$cardAct.Controls.Add($btnInstall)
$cardAct.Controls.Add($btnTestPop)
$cardAct.Controls.Add($btnOpenLog)
$cardAct.Controls.Add($btnUninstall)
$cardAct.Controls.Add($btnBuildDlls)

# Card 4: Activity Log Console
$cardLog = Create-Card 16 406 712 152 "4. Output Log"
$cardLog.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$form.Controls.Add($cardLog)

$txtConsole = New-Object System.Windows.Forms.RichTextBox
$txtConsole.Location = New-Object System.Drawing.Point(12, 32)
$txtConsole.Size = New-Object System.Drawing.Size(688, 108)
$txtConsole.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$txtConsole.BackColor = $bgInput
$txtConsole.ForeColor = [System.Drawing.Color]::FromArgb(210, 216, 224)
$txtConsole.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$txtConsole.ReadOnly = $true
$txtConsole.Font = New-Object System.Drawing.Font("Consolas", 9)
$cardLog.Controls.Add($txtConsole)

foreach ($c in @($cardGame, $cardCfg, $cardAct)) {
    $c.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
}

# ---------------------------------------------------------------------------
# Helper Logic Functions
# ---------------------------------------------------------------------------
function Find-TargetLoaderDll([string]$dir) {
    if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir -PathType Container)) { return $null }
    $names = @(
        "uplay_r1_loader64.dll",
        "upc_r1_loader64.dll",
        "uplay_r1_loader.dll",
        "upc_r1_loader.dll",
        "uplay_r2_loader64.dll",
        "upc_r2_loader64.dll",
        "uplay_r2_loader.dll",
        "upc_r2_loader.dll"
    )
    foreach ($n in $names) {
        $p = Join-Path $dir $n
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return $null
}

function Refresh-GameDetection {
    $dir = $txtGameDir.Text.Trim('"').Trim()
    $dll = Find-TargetLoaderDll $dir
    if (-not $dll) {
        $lblDetect.Text = "Detected DLL: None found in selected folder"
        $lblDetect.ForeColor = $mutedFg
        return
    }
    $pe = Get-PeInfoGui $dll
    $leaf = Split-Path $dll -Leaf
    $isOurs = $pe.Exports -contains "UPLAY_PROXY_IsUniversalBridge"
    $isR2 = ($leaf -match '_r2_') -or (($pe.Exports | Where-Object { $_ -like 'UPC_*' }).Count -gt 0)
    $proto = if ($isR2) { "R2" } else { "R1" }
    $status = if ($isOurs) { "Proxy Installed" } else { "Original / Unpatched" }
    $lblDetect.Text = "Detected DLL: $leaf  |  Protocol: Uplay $proto  |  Arch: $($pe.Arch)  |  Status: $status"
    $lblDetect.ForeColor = if ($isOurs) { [System.Drawing.Color]::FromArgb(74, 222, 128) } else { [System.Drawing.Color]::FromArgb(147, 197, 253) }

    $iniPath = Join-Path $dir "uplay_ach_map.ini"
    if (Test-Path -LiteralPath $iniPath -PathType Leaf) {
        foreach ($ln in (Get-Content -LiteralPath $iniPath)) {
            $t = $ln.Trim()
            if ($t -match '^SteamAppId\s*=\s*(\d+)' -and [string]::IsNullOrWhiteSpace($txtAppId.Text)) {
                $txtAppId.Text = $Matches[1]
            } elseif ($t -match '^IdOffset\s*=\s*(-?\d+)') {
                $v = [int]$Matches[1]
                if ($v -ge $numOffset.Minimum -and $v -le $numOffset.Maximum) { $numOffset.Value = $v }
            } elseif ($t -match '^WriteGoldberg\s*=\s*(.+)$') {
                $chkGoldberg.Checked = ($Matches[1].Trim() -in @("1","true","True"))
            } elseif ($t -match '^WriteGSE\s*=\s*(.+)$') {
                $chkGSE.Checked = ($Matches[1].Trim() -in @("1","true","True"))
            }
        }
    }
}

$savedKeyPath = Join-Path $ScriptRoot "steam_api_key.txt"
if (Test-Path -LiteralPath $savedKeyPath -PathType Leaf) {
    $k = (Get-Content -LiteralPath $savedKeyPath -Raw).Trim()
    if ($k) {
        $txtApiKey.Text = $k
        $chkSaveKey.Checked = $true
    }
}

$chkShowKey.Add_CheckedChanged({
    $txtApiKey.UseSystemPasswordChar = (-not $chkShowKey.Checked)
})

$cmbPreset.Add_SelectedIndexChanged({
    $sel = $KnownGames[$cmbPreset.SelectedIndex]
    if ($sel.AppId) { $txtAppId.Text = $sel.AppId }
})

$btnBrowse.Add_Click({
    $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
    $fbd.Description = "Select the game folder containing uplay/upc_r1 or r2 loader DLL"
    $curDir = $txtGameDir.Text.Trim('"').Trim()
    if (-not [string]::IsNullOrWhiteSpace($curDir) -and (Test-Path -LiteralPath $curDir -PathType Container)) {
        $fbd.SelectedPath = $curDir
    }
    if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $txtGameDir.Text = $fbd.SelectedPath
        Refresh-GameDetection
    }
})

$txtGameDir.Add_Leave({ Refresh-GameDetection })

$btnBuildDlls.Add_Click({
    $bat = Join-Path $ScriptRoot "build_mingw.bat"
    if (-not (Test-Path -LiteralPath $bat)) {
        Append-Console "build_mingw.bat not found in $ScriptRoot" $accentR
        return
    }
    Append-Console "Launching build_mingw.bat..." ([System.Drawing.Color]::FromArgb(147, 197, 253))
    Start-Process -FilePath $bat -WorkingDirectory $ScriptRoot | Out-Null
})

$btnInstall.Add_Click({
    $gameDir = $txtGameDir.Text.Trim('"').Trim()
    $appId   = $txtAppId.Text.Trim()
    $apiKey  = $txtApiKey.Text.Trim()
    $setupScript = Join-Path $ScriptRoot "setup_game.ps1"

    if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
        Append-Console "setup_game.ps1 not found next to GUI." $accentR
        return
    }
    if ([string]::IsNullOrWhiteSpace($gameDir) -or -not (Test-Path -LiteralPath $gameDir -PathType Container)) {
        Append-Console "Please select a valid game folder first." $accentR
        return
    }
    if (-not ($appId -match '^\d+$')) {
        Append-Console "Please enter a numeric Steam AppID (or pick a game preset)." $accentR
        return
    }

    if ($chkSaveKey.Checked -and $apiKey) {
        [System.IO.File]::WriteAllText($savedKeyPath, $apiKey, (New-Object System.Text.UTF8Encoding $false))
    } elseif (-not $chkSaveKey.Checked -and (Test-Path -LiteralPath $savedKeyPath)) {
        Remove-Item -LiteralPath $savedKeyPath -Force -ErrorAction SilentlyContinue
    }

    $saveFmt = if ($chkGoldberg.Checked -and $chkGSE.Checked) { "Both" }
               elseif ($chkGSE.Checked) { "GSE" }
               else { "Goldberg" }

    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $btnInstall.Enabled = $false
    try {
        Append-Console "Installing proxy for AppID $appId ($saveFmt)..." ([System.Drawing.Color]::FromArgb(147, 197, 253))
        $argsList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $setupScript, "-GameDir", $gameDir, "-SteamAppId", $appId, "-SaveFormat", $saveFmt, "-NonInteractive")
        if ($apiKey) { $argsList += @("-SteamApiKey", $apiKey) }

        $out = & powershell.exe @argsList 2>&1
        foreach ($line in $out) {
            $s = "$line"
            if ($s -match '\[ERROR\]') { Append-Console $s $accentR }
            elseif ($s -match '\[WARN\]') { Append-Console $s ([System.Drawing.Color]::FromArgb(250, 204, 21)) }
            elseif ($s -match '\[OK\]') { Append-Console $s ([System.Drawing.Color]::FromArgb(74, 222, 128)) }
            else { Append-Console $s }
        }

        $iniPath = Join-Path $gameDir "uplay_ach_map.ini"
        if (Test-Path -LiteralPath $iniPath -PathType Leaf) {
            $offsetVal = [int]$numOffset.Value
            $wgVal = if ($chkGoldberg.Checked) { "1" } else { "0" }
            $wgseVal = if ($chkGSE.Checked) { "1" } else { "0" }
            $rawIni = Get-Content -LiteralPath $iniPath
            $updatedIni = foreach ($ln in $rawIni) {
                if ($ln -match '^IdOffset\s*=') { "IdOffset = $offsetVal" }
                elseif ($ln -match '^WriteGoldberg\s*=') { "WriteGoldberg = $wgVal" }
                elseif ($ln -match '^WriteGSE\s*=') { "WriteGSE = $wgseVal" }
                else { $ln }
            }
            [System.IO.File]::WriteAllLines($iniPath, [string[]]$updatedIni, (New-Object System.Text.UTF8Encoding $false))
        }
        Refresh-GameDetection
        Append-Console "Done." ([System.Drawing.Color]::FromArgb(74, 222, 128))
    } catch {
        Append-Console "Install failed: $($_.Exception.Message)" $accentR
    } finally {
        $btnInstall.Enabled = $true
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
})

$btnTestPop.Add_Click({
    $gameDir = $txtGameDir.Text.Trim('"').Trim()
    $achId   = [int]$numTestAch.Value
    $testScript = Join-Path $ScriptRoot "test_notification.ps1"

    if ([string]::IsNullOrWhiteSpace($gameDir) -or -not (Test-Path -LiteralPath $gameDir -PathType Container)) {
        Append-Console "Select a configured game folder first to run a live notification test." $accentR
        return
    }
    if (-not (Test-Path -LiteralPath $testScript -PathType Leaf)) {
        Append-Console "test_notification.ps1 not found next to GUI." $accentR
        return
    }

    $dll = Find-TargetLoaderDll $gameDir
    if (-not $dll) {
        Append-Console "No loader DLL found in $gameDir" $accentR
        return
    }

    $arch = (Get-PeInfoGui $dll).Arch
    Append-Console "Triggering test achievement #$achId on $(Split-Path $dll -Leaf) ($arch)..." ([System.Drawing.Color]::FromArgb(196, 181, 253))

    try {
        if ($arch -eq "x86" -and [IntPtr]::Size -eq 8) {
            $ps32 = "$env:windir\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
            & $ps32 -NoProfile -ExecutionPolicy Bypass -File $testScript -InternalDllCall $dll -InternalMode "SafeTest" -AchievementId $achId | Out-Null
            Append-Console "Triggered via x86 SysWOW64 host (ID=$achId). Check Achievement Watcher popup!" ([System.Drawing.Color]::FromArgb(74, 222, 128))
        } else {
            $res = [UbisoftGuiNative]::InvokeSafeTest($dll, [uint32]$achId)
            Append-Console "SafeTest($achId) returned $res. Check Achievement Watcher popup!" ([System.Drawing.Color]::FromArgb(74, 222, 128))
        }
    } catch {
        Append-Console "Test failed: $($_.Exception.Message)" $accentR
    }
})

$btnOpenLog.Add_Click({
    $gameDir = $txtGameDir.Text.Trim('"').Trim()
    if ([string]::IsNullOrWhiteSpace($gameDir)) {
        Append-Console "Select a game folder first." $accentR
        return
    }
    $logFile = Join-Path $gameDir "uplay_ach_debug.log"
    if (Test-Path -LiteralPath $logFile -PathType Leaf) {
        Start-Process notepad.exe -ArgumentList "`"$logFile`"" | Out-Null
    } else {
        Append-Console "Debug log not found yet at: $logFile" ([System.Drawing.Color]::FromArgb(250, 204, 21))
    }
})

$btnUninstall.Add_Click({
    $gameDir = $txtGameDir.Text.Trim('"').Trim()
    $setupScript = Join-Path $ScriptRoot "setup_game.ps1"
    if ([string]::IsNullOrWhiteSpace($gameDir) -or -not (Test-Path -LiteralPath $gameDir -PathType Container)) {
        Append-Console "Select a game folder first." $accentR
        return
    }
    $ans = [System.Windows.Forms.MessageBox]::Show(
        "Restore original Ubisoft DLL and remove proxy files from this folder?",
        "Confirm Uninstall",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    try {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setupScript -GameDir $gameDir -Uninstall 2>&1
        foreach ($line in $out) { Append-Console "$line" }
        Refresh-GameDetection
    } catch {
        Append-Console "Uninstall failed: $($_.Exception.Message)" $accentR
    }
})

Append-Console "Ready. Select a game folder, choose a preset or enter a Steam AppID, and click Install / Update."
[UbisoftGuiNative]::HideConsole()
[void]$form.ShowDialog()
