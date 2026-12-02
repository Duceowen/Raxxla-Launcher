# Raxxla Launcher - Full Edition

This is the full Raxxla Launcher package: the GUI wizard, account/profile
switching, ED-UP updates, EDMC profile snapshots, presets, companion tools,
VR cockpit helpers, and OpenKneeboard/HWiNFO support.

## Install

1. Extract the ZIP.
2. Double-click `Install-Raxxla.cmd`.

Install location:

```text
%LOCALAPPDATA%\Raxxla-Full
```

Desktop shortcuts:

- `Raxxla` — opens the full GUI
- `Raxxla Quick Launch` — hidden auto-detect launch

If shortcuts are missing later, double-click `Create-Shortcuts.cmd`. It recreates both desktop shortcuts without reinstalling.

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
- ED-UP update
- EDMC profile save/switch

If Elite is already running, Raxxla asks which EDMC profile to load,
swaps it safely, and restores the main profile when Elite exits.

## Presets

- Minimal — no companions
- Core — EDMC
- Exploration — EDMC, Observatory, SrvSurvey, EDJP, EDOMH
- SRV — EDMC, SrvSurvey, EDOMH
- VR — EDMC, OpenKneeboard
- EDCoPilot — EDCoPilot
- Research — Inara, EDSM, EDTools, Raven Colonial, EDJP, EDOMH
- Custom — checked tools

Missing optional tools are skipped and their download URL is written to the log.
Installing optional tools is opt-in.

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
