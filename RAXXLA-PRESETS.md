# Raxxla launch presets

Raxxla can now launch companion tools in preset groups. These tools are launched in addition to the existing Elite/EDMC flow.

## Presets

| Preset | Launches |
|---|---|
| Minimal | No companion tools |
| Core | EDMC |
| Exploration | EDMC, Observatory, SrvSurvey, EDJP, EDOMH |
| SRV | EDMC, SrvSurvey, EDOMH |
| VR | EDMC, OBS (replay buffer); Desktop+ can pin the Modern Overlay standalone window in VR |
| EDCoPilot | EDCoPilot |
| Research | Inara, EDSM, EDTools, Raven Colonial, EDJP, EDOMH |
| Custom | Whatever is checked in the launcher |

## Tool rules

- Website tools open in Firefox.
- Installed Windows tools launch by executable path.
- Missing tools are skipped and their download page is written to the Raxxla log.
- Tools already running are skipped.
- `EDHM` is skipped in multi-instance mode because it is single-session.
- `EDHM UI` and `EDHM_2DMigoto` are auto-updated before launch when `settings.auto_update_companions` is true.
- EDHM UI updates are downloaded from BlueMystical/EDHM_UI, hash-verified, and installed silently.
- `EDHM_2DMigoto` updates only `d3d11_edhm.dll`, leaving EDUP's `d3d11.dll` untouched.
- Both updaters create backups before applying changes.
- `EDCoPilot` is optional because it has its own installer, EULA, and telemetry.
- `EDJP` requires the .NET 8 Desktop Runtime.
- Per-account EDMC plugins are still handled by the existing Raxxla profile snapshot system.

## Config

Tool paths, URLs, presets, and the default preset live in:

```text
%LOCALAPPDATA%\Raxxla-Full\RaxxlaConfig.json
```
