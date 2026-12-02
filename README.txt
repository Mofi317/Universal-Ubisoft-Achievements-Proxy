====================================================================
  Universal Ubisoft Achievements Proxy (R1 + R2 | x86 & x64) - GUI
====================================================================

Automatic achievement bridge for Ubisoft games using Uplay R1 or R2
(32-bit and 64-bit) with Achievement Watcher (Goldberg / GSE).

1. Launch
   Double-click Run_Tool.bat to open the graphical interface.
   (If dist\ DLLs are not yet built, click "Build DLLs" once.)

2. Install on a Game
   - Click "Browse..." and select the folder containing the game's
     uplay_r1_loader*.dll / upc_r1_loader*.dll or uplay_r2_loader*.dll.
   - Select a Game Preset or enter the Steam AppID manually.
   - Optionally enter a Steam Web API Key (if left blank, the tool checks
     Achievement Watcher's local cache and public Steam achievement data).
   - Click "Install / Update".

3. Test & Verify
   - Keep Achievement Watcher running in the background.
   - Pick a "Test Ach #" and click "Test Notification" to verify popups.
   - After unlocking your first real achievement in-game, click
     "Open Debug Log" to confirm ID alignment (adjust "ID Offset" if needed).

4. Restore Original Files
   - Select the game folder and click "Uninstall" to restore the original
     loader DLL and clean up proxy files.
