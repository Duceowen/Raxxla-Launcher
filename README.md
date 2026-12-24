# Raxxla Launcher

A small Windows launcher for Elite Dangerous. It starts Elite with the right controller bindings, optionally starts companion tools you pick, and closes those companions when you exit Elite.

Built quickly with AI assistance, so review it before you run it, and back up anything you care about.

## Setup

1. Double-click `Setup-Raxxla.cmd` (or run `Raxxla.cmd`, which runs setup on first use).
2. Setup finds Steam, Elite, your bindings and TARGET. For anything it cannot find, it asks for a path (Enter to skip).
3. Setup asks which controller your current bindings are for, then asks you to set up Elite for the other controller and save it as a Custom preset. The launcher needs both to switch automatically.
4. Setup writes its settings files in this folder and can create two Desktop shortcuts.

Setup adds the companion tools it finds installed (EDMC, OBS, Observatory, SrvSurvey, EDHM UI, EDCoPilot). It does not add anything else.

## Linking your own tools

Click **TOOLS** in the launcher window to add, change or remove companion tools. A tool is either a program (pick its `.exe` with Browse, and add any arguments it needs) or a web page. Tick the tools you want in the main window. They start when you press LAUNCH, and the programs are closed when Elite exits.

Re-run setup any time to change paths or accounts. Tools you added yourself are kept. If you save a new Custom preset under a different name, re-run setup so the launcher uses the new file.

## What the launcher does on Launch

1. Checks Elite is not already running.
2. Switches your Elite bindings to the chosen controller type (Auto, Pad, Sticks, or KeyboardMouse). Before each switch it saves a copy of the bindings it replaces to `history\`.
3. Starts TARGET minimized, if you configured it.
4. Starts the launch target (MinEdLauncher or Steam).
5. Starts the companion tools you ticked. Web links open in your default browser.
6. Starts a small watcher. When Elite exits, the watcher asks the companion tools it started to close and waits for each to exit. A tool with an unsaved-changes prompt may stay open; the watcher tells you in a popup instead of leaving it silently. OBS is the one exception: if it will not close (an error box is up, or its graphics died in a driver reset) and its log shows it is not recording, streaming or saving a replay, the watcher force-closes it.

TARGET is never closed by the watcher.

## Files this launcher writes

All of these are in the launcher folder unless noted:

- `RaxxlaConfig.json`: your accounts, tool list and settings (written by setup, updated by the launcher's window).
- `config.json`, `state.json`: binding switch settings (written by setup).
- `Bindings\Pad.binds.xml`, `Bindings\Sticks.binds.xml`: copies of your gamepad and sticks bindings.
- `history\`: copies of bindings files before each switch.
- `logs\`: launch and watcher logs.
- Desktop: `Raxxla.lnk` and `Raxxla Quick Launch.lnk`, only if you say yes in setup.

Elite's bindings file (`Options\Bindings\Custom.*.binds` in your Elite local app data folder) is replaced when a switch changes controller type. The previous version is kept in `history\`.

## What it does not touch

- It does not read, copy or store Frontier, EDMC or any other login or token.
- It does not change Elite's graphics, display or video settings.
- It does not change EDMC, OBS, Observatory or overlay settings.
- Intro videos are only renamed when you tick "Skip intro videos". Those files are the Elite intro `.webm` files in the game's `Movies` folder, renamed to `*.raxxla_skip`. Untick it to rename them back.
- It downloads nothing and installs nothing. It does not use the internet, except that web links you tick open in your browser.
- It does not write to the game folder, except the intro video renames described above.

## Known limits

- Binds switching needs both controller bindings saved in Elite. Until both exist, switching does nothing useful.
- Setup copies the bindings file it finds at setup time. Re-run setup after changing the preset name.
- Companion tools are asked to close, not forced, except a stuck OBS that has nothing to lose (see above). Tools with save prompts may stay open, and you get a popup saying so.
- Before launching, companions that are already running are checked. OBS is restarted when Windows reset the graphics driver after OBS started, or its log shows graphics errors, unless it is recording. Another tool that is not responding gets a popup asking whether to restart it.
- This version has not been tested end to end on a real Elite install.

## Logs

Launch logs are in `logs\raxxla-<date>.log`. Watcher logs are in `logs\companions-<date>.log`. Logs contain your local paths and account name. Redact them before sharing.

## License

MIT. See `LICENSE`.
