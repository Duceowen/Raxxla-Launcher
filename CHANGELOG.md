# Changelog

## Unreleased

- Raxxla is now just a launcher. The update center, updater scripts, tool presets and suggested graphics/overlay settings from the 2.x Full edition are gone. It downloads and installs nothing.
- New **TOOLS** window: link any program or web page as a companion tool, with Browse, arguments, add and remove.
- Setup no longer adds a built-in list of suggested websites; it only adds the companion tools it finds installed.
- Re-running setup keeps the tools you added yourself.
- Companions that will not close after Elite exits now get a popup instead of a hidden log line.
- A stuck OBS is force-closed after Elite exits when its log shows it is not recording, streaming or saving a replay (for example after a graphics driver reset left it behind an encoder error box).
- Before launching, companions that are already running are health-checked. OBS is restarted if the graphics driver was reset after it started or its log shows graphics errors; it is left alone with a popup if it is recording. Other tools that are not responding get a popup offering a restart.
- The close watcher now checks each process's start time, so a reused process id is never closed by mistake.
- Removed OpenKneeboard from default tools, VR preset, helper scripts, and VR cockpit docs; VR overlay flow now relies on Desktop+ / EDMC Modern Overlay standalone mode.
- Removed HWiNFO auto-start helper from the launcher package.
- Cleaned up stale preset documentation to match actual preset definitions.

## v2.0.9

- Added `/steam` to default MinEdLauncher arguments (`/steam /edo /autorun /autoquit`) so MinEdLauncher uses Steam auth instead of defaulting to Dev platform and crashing with `NotImplementedException` in `Api.authenticate`.

## v2.0.8

- Switched default launch route from `steam.exe -gameidlaunch 359320` to `MinEdLauncher.exe /edo /autorun /autoquit` when MinEdLauncher is detected, to avoid Steam "still running" stale-state reports.
- Setup now writes MinEdLauncher as `GameTarget` when available; falls back to Steam gameidlaunch only when MinEdLauncher is not found.
- Session watcher now waits up to 90s after Elite exits for `EliteDangerous64/EDLaunch/MinEdLauncher` to clear naturally before finishing, without killing MinEdLauncher.

## v2.0.7

- Preserved EDMC Frontier CAPI auth (`cmdrs` / `fdev_apikeys`) across Raxxla profile switch/restore so stale profile snapshots do not overwrite fresh tokens and cause repeated EDMC verify prompts or 401 refresh loops.
- Profile restore now backs up the live EDMC auth state before restoring a main snapshot, then reapplies the live auth.
- Session watcher now logs lingering `EliteDangerous64`/`EDLaunch`/`MinEdLauncher` processes after game exit to help diagnose Steam "still running" reports.

## v2.0.6

- Added **EDHaptics** as an explicit optional companion tool; it no longer waits for the game to exit and no longer has an "On Exit" name.
- Fixed the launch mutex being inherited by long-lived child processes, which caused "Another Elite launch wrapper is already running" after restarts.
- Replaced `Get-FileHash` with a direct .NET SHA256 call so binding verification works in hidden launcher sessions.

## v2.0.5

- MinEdLauncher cleanup now waits for the actual game process before closing the wrapper window.

## v2.0.4

- Fixed the shortcut confirmation dialog showing literal escape characters instead of plain text.

## v2.0.3

- Both desktop shortcuts now launch through a hidden wrapper, so no black PowerShell console appears.
- Added a green Raxxla icon to the shortcuts and all launcher windows.
- Companion tools (OBS, EDMC, Command Center) are no longer force-started by the core game path. Only tools selected in the GUI preset are started.
- OBS stuck on an Error/Crash window is closed and relaunched with the replay buffer; the crash-recovery dialog is answered automatically with "Run in Normal Mode".
- Leftover MinEdLauncher windows are closed once the game is running.
- Added a visible **SHORTCUTS** button to the GUI to recreate both desktop shortcuts.
- The install folder hides helper scripts so only the obvious entry points are shown.

## v2.0.2

- Fixed fresh installs failing with "Variant marker missing" by generating `state.json` during setup.
- Replaced the old `UPDATE ED-UP` button with a full **UPDATES** center.
- Update center offers ED-UP, EDMC plugins, EDHM UI, EDHM 2DMigoto runtime, and companion app checks.
- Auto-update is opt-in via `update_policy`: `off`, `check`, or `auto`.
- GitHub update checks now record SHA256 digest availability; updates without a digest remain check-only.
- EDHM 2DMigoto is treated as an update-only runtime component.
- No automatic plugin installation; plugin updates remain check-only with download links.

## v2.0.1

- Added `Create-Shortcuts.cmd` / `Create-Shortcuts.ps1`.
- Setup supports `-ShortcutsOnly` to recreate shortcuts without reinstalling.

## v2.0.0

- Restored the full Raxxla Launcher for public release.
