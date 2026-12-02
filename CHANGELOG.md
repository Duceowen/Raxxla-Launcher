# Changelog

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
