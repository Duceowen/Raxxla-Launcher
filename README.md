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

`auto_update_companions` in `RaxxlaConfig.json` defaults to `false`.

ED-UP checks can be run from the GUI. EDHM UI and EDHM 2DMigoto auto-updates
are disabled by default; when enabled they verify SHA256 and create backups.

## Privacy

This launcher does not collect telemetry and does not ask for Inara, EDSM,
Frontier, or API credentials. It only opens websites that are selected in
the tool list.

## License

MIT. See `LICENSE`.
