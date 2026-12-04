# Raxxla Smoke Test Checklist

Run on your machine after changes.

## Core
- [ ] GUI opens, selections persist after relaunch.
- [ ] Display: Monitor/HMD, Controls: Auto/Sticks/Gamepad/KeyboardMouse.
- [ ] Optional tools list shows `(install)` labels; checked tools persist.
- [ ] Skip intro videos toggle persists and restores videos when disabled.

## Launch
- [ ] Single-account launch works (Steam/MinEdLauncher).
- [ ] Multi-copy 2+ accounts launches in priority order; invalid targets skipped with clear log.
- [ ] OBS args include `--scene` / `--collection` when configured.

## EDMC / CAPI
- [ ] EDMC profile switch on launch; profile restored on exit.
- [ ] No spurious Frontier CAPI login prompt after switches.
- [ ] `\Sidewinder HWiNFO Autostart` disabled (admin).

## ED-UP
- [ ] If EDHM proxy (`d3d11_edhm.dll`) is present, launcher ensures ED-UP INI chain points to it where applicable (logged).

## Haptics / Installs
- [ ] EDHaptics install runs when selected (game closed, payload present).

## Rust (optional fast path)
- [ ] `raxxla-launcher prepare --config <elite-config> --dry-run`
- [ ] `raxxla-launcher run --config <RaxxlaConfig.json> --elite-config <elite-config> --dry-run --instances 2`
