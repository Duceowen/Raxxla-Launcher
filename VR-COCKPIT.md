# Raxxla VR cockpit (Quest 3 / SteamVR)

## What is installed/configured

- OpenKneeboard 1.12.14 installed via winget.
- OpenXR API layer registered for SteamVR:
  `C:\Program Files\OpenKneeboard\bin\OpenKneeboard-OpenXR.json`
- UAC policy enabled (`ConsentPromptBehaviorAdmin=2`, `PromptOnSecureDesktop=1`) because OpenKneeboard refuses to run otherwise. Raxxla starts OpenKneeboard and HWiNFO through elevated scheduled tasks, so no prompts should appear during play.
- OBS scene collection `Elite_VR_DeskCam` created as a copy of the existing Elite collection with a `USB HOTAS Webcam` source. Existing collections are untouched.
- Borderless webcam window uses ffmpeg/ffplay (`Raxxla DeskCam`) so OpenKneeboard can capture a clean camera feed without OBS UI.
- One-click launcher: `%LOCALAPPDATA%\Raxxla-Full\Start-EliteVR-Cockpit.ps1`

## Required before first VR session

1. **Reboot once** so the UAC policy change takes effect. OpenKneeboard will not start until this is done.
2. Launch OpenKneeboard once and let it create `Saved Games\OpenKneeboard`.
3. In OpenKneeboard settings, enable multiple views and add:
   - **Discord Bot view** — window capture of Discord, positioned beside the cockpit HUD. Enable interactive mouse only if OpenKneeboard reports support for it.
   - **Desk camera view** — window capture of `Raxxla DeskCam`, positioned below/tilted toward the HOTAS and keyboard.
4. If the webcam image is mirrored or upside down, edit the `-vf` option in `Start-EliteVR-Cockpit.ps1`:
   - mirrored: `hflip`
   - inverted: `vflip`
   - rotated: `transpose=1` or `transpose=2`

## One-click launch

Run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%LOCALAPPDATA%\Raxxla-Full\Start-EliteVR-Cockpit.ps1" -Mode Sticks
```

It starts Discord, OBS (`Elite_VR_DeskCam`), the borderless webcam, OpenKneeboard, then Elite through Raxxla. It closes only tools it started when Elite exits.

## Backups

`%LOCALAPPDATA%\Raxxla-Full\backups\vr-cockpit`
