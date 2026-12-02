# Raxxla Portable

A quiet, optional launcher for Elite Dangerous and companion tools.

## Default behavior

The first run asks only three things:

1. How to launch Elite.
2. Whether to include optional companions.
3. Whether to check/update tools.

The default is **Minimal**:

- Elite only
- no EDMC
- no EDHM
- no overlays
- no automatic updates
- no account prompts
- no firewall, UAC, router, or service changes

## Optional presets

| Preset | Meaning |
|---|---|
| Minimal | Elite only |
| EDMC | Elite + EDMC |
| Exploration | EDMC, Observatory, SrvSurvey, EDJP, EDOMH |
| VR | EDMC + OpenKneeboard |
| Custom | Tools selected in the Optional Tools page |

## Configure

Run:

```powershell
powershell -ExecutionPolicy Bypass -File .\Raxxla.ps1 -Configure
```

This opens the Optional Tools page. It lists installed and missing tools, and lets you choose a preset or custom tools.

## Updates

`update_policy` in `%LOCALAPPDATA%\Raxxla\config.json`:

- `none` — do not check
- `notify` — check and log available updates
- `auto` — apply EDHM UI and EDHM 2DMigoto updates automatically before launch

Automatic updates are limited to EDHM UI and EDHM 2DMigoto. Both verify SHA256 and create backups.

## Install

Extract the ZIP, then double-click:

```text
Install-Raxxla.cmd
```

To run directly from the extracted folder without installing, double-click:

```text
Raxxla.cmd
```

Do not double-click `Raxxla.ps1`; Windows usually opens PowerShell scripts in Notepad.

Advanced/manual install:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-Raxxla.ps1
```

Install location:

```text
%LOCALAPPDATA%\Raxxla
```

No administrator rights are required.

## Privacy

Raxxla Portable does not collect or send telemetry. It does not ask for Inara, EDSM, Frontier, or API credentials. It only opens websites that you choose.

## License

MIT. See `LICENSE`.
