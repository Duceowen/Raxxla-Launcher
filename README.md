<img width="591" height="933" alt="image" src="https://github.com/user-attachments/assets/6828f034-d2c5-4256-b47e-a93b8e037771" />
# Raxxla Launcher - Full Edition

This is the full Raxxla Launcher package: the GUI wizard, account/profile
switching, ED-UP updates, EDMC profile snapshots, presets, companion tools,
and VR overlay support via Desktop+ / EDMC Modern Overlay.

## Install

1. Extract the ZIP.
2. Double-click `Install-Raxxla.cmd`.

Install location:

```text
%LOCALAPPDATA%\Raxxla-Full
```

Desktop shortcuts (both use the green Raxxla icon and open with no console window):

- `Raxxla` - opens the full GUI
- `Raxxla Quick Launch` - silent Minimal launch with no updates

If shortcuts are missing later, double-click `Create-Shortcuts.cmd`, or open the GUI and click **SHORTCUTS**. Helper scripts are hidden in the install folder to keep it tidy; use the shortcuts or `.cmd` files to run Raxxla.

No administrator rights are required.

## Full GUI

The Raxxla GUI includes:

- Account selection
- Control mode detection
- Flat/VR mode
- Store selection
- 1–4 instances
- Companion presets
- Custom companion tool selection
- ED-UP update center
- EDMC profile save/switch
- SHORTCUTS - recreate both desktop shortcuts

If Elite is already running, Raxxla asks which EDMC profile to load,
swaps it safely, and restores the main profile when Elite exits.

## Presets

- Minimal — no companions
- Core — EDMC
- Exploration — EDMC, Observatory, SrvSurvey, EDJP, EDOMH
- SRV — EDMC, SrvSurvey, EDOMH
- VR - EDMC, OBS (replay buffer); use Desktop+ to pin the Modern Overlay window in VR
- EDCoPilot — EDCoPilot
- Research — Inara, EDSM, EDTools, Raven Colonial, EDJP, EDOMH
- Custom — checked tools

Missing optional tools are skipped and their download URL is written to the log.
Installing optional tools is opt-in.

## EDHaptics

`EDHaptics` is an opt-in tool in the companion checklist. Selecting it runs
`Install-EDHaptics.ps1`, which installs the staged haptics payload into the
game folder immediately. It refuses to run while Elite is open and leaves
existing files untouched. Nothing is installed on game exit.

## Updates

Use the **UPDATES** button in the Raxxla GUI. It offers:

- ED-UP
- EDMC plugins
- EDHM UI
- EDHM 2DMigoto runtime
- Companion apps used at launch

`update_policy` in `RaxxlaConfig.json` controls launch-time behavior:

- `off` — no checks or updates
- `check` — check only and report
- `auto` — apply safe updates before launch

Auto-apply is opt-in. Only tools with verified hash-checked updaters are applied
automatically. EDMC plugins and third-party companion apps are check-only with
download links when no safe updater exists. EDHM 2DMigoto is an update-only
runtime component for EDHM, not a companion app to launch.

## Privacy

This launcher does not collect telemetry and does not ask for Inara, EDSM,
Frontier, or API credentials. It only opens websites that are selected in
the tool list.

## License

MIT. See `LICENSE`.
