# Smoke test

Run after setup on a real Elite install.

## Setup
- [ ] `Setup-Raxxla.cmd` finds Elite, Steam and your bindings (or asks for them).
- [ ] Both Pad and Sticks bindings are saved in `Bindings\`.
- [ ] `RaxxlaConfig.json`, `config.json` and `state.json` exist and no game file changed.

## Launch
- [ ] Launch with a gamepad connected: bindings switch to Pad, TARGET starts minimized (if configured), Elite starts.
- [ ] Launch with sticks only: bindings switch to Sticks.
- [ ] Launching while Elite runs shows "Elite is already running" and does nothing else.
- [ ] A `history\` copy is made when bindings change.

## Companions
- [ ] Ticked companion tools start; unticked ones do not.
- [ ] When Elite exits, ticked companions close after about 20 seconds. TARGET stays open.
- [ ] A companion with an unsaved-changes prompt stays open and a popup names it.
- [ ] OBS stuck behind an error box after Elite exits, with nothing recording: it is force-closed and `logs\companions-*.log` says why.
- [ ] Same, but while recording: OBS stays open and a popup says it is still recording.
- [ ] OBS left running after a graphics driver reset: the next launch logs `HEALTH:`, closes it and starts a fresh copy.

## Intro videos (only if enabled)
- [ ] With the box ticked, the intro `.webm` files in `Movies` are renamed to `*.raxxla_skip`.
- [ ] Unticking it renames them back.
