<img width="591" height="933" alt="image" src="https://github.com/user-attachments/assets/6828f034-d2c5-4256-b47e-a93b8e037771" />

# Raxxla Launcher (Full Edition)

> **Transparency note (plain language):** This project was put together quickly with heavy assistance from AI tools (“vibe coded”). It may contain rough edges. Please review scripts before running them, back up important files, and use at your own risk.

Raxxla Launcher is a Windows PowerShell + GUI helper for managing **Elite Dangerous** launch workflows: choosing accounts/stores, launching via configured launchers (e.g. MinEdLauncher), optional companion tools, EDMC profile handling/sandboxing helpers, and a few quality-of-life toggles. It is **not** affiliated with Frontier Developments.

## What this program does (high level)

- Presents a GUI (and CLI flags) to pick account, control mode hints, display mode (Auto/Monitor/HMD), store, instance count, optional tools, and launch order.
- Launches Elite (or the configured launcher entry) using your own configured paths in `RaxxlaConfig.json`.
- Can start/stop or coordinate optional companion tools you enable (EDMC, OBS-related helpers, etc., depending on your config).
- Manages **EDMC profile switching/sandboxing** features to reduce cross-account confusion (see code in repo for exact behavior). These operate on **files on your PC** that you point the launcher at.
- Writes **local log files** under the `logs\` folder next to the launcher (e.g. `raxxla-YYYYMMDD.log`) to help troubleshoot problems. Logs may include file paths and tool names you configured — **review logs before sharing them publicly**.
- Optional: **Skip intro videos** (see below). This changes only Elite **movie files** in the game’s `Movies` folders by renaming them with a `.raxxla_skip` suffix when enabled, and renames them back when disabled.

## What this program does **not** do

- It does **not** include telemetry, analytics, or “phone home” reporting to the author.
- It does **not** ask you for Frontier/Steam/Epic/EDSM/Inara credentials inside this launcher’s normal flow (any sign-in happens in the external apps you already use).
- It does **not** upload your personal files anywhere as part of normal operation.
- **Game launching and account/authentication for Elite Dangerous are handled by the game, Steam/Epic/Frontier/Microsoft Store launchers, and tools like MinEdLauncher** — not by this launcher storing your platform passwords. You remain responsible for those accounts and for keeping them secure.

## Safety and your data (read this)

**Your data safety is the priority.** This repository and the shipped scripts are provided as-is.

- **Local configuration only:** Settings are stored in `RaxxlaConfig.json` in the launcher folder (created/updated by the app). That file can contain **paths on your computer** and **labels you choose** (e.g. account display names). **Do not publish `RaxxlaConfig.json`** if it contains information you do not want public.
- **No intentional collection of personal data by this tool:** The launcher does not implement account harvesting. However, **you** configure paths and names; those are written to local files you control.
- **Logs:** Diagnostic logs are written locally under `logs\`. They can reveal machine-specific paths. Treat logs like you would any debug output before posting online.
- **Backups/history you may have had:** Older versions of this project sometimes included backup/config snapshots. **Current sanitized releases should not ship your personal backups.** If you are preparing a public fork, delete any `*.bak` files, any `history\` folder contents, and any files that contain your usernames/paths before committing.
- **If you must store sensitive identifiers:** avoid putting secrets into repo files. Prefer environment-specific local config that is gitignored. This project’s design assumes local JSON config; **do not commit real `RaxxlaConfig.json` with personal details**.
- **Hashing note:** This launcher does **not** require hashing of “personal data” in normal use because it does not build a database of your identity — it reads/writes local config you provide. If you extend the code, **do not log or persist credentials**; if you ever need to correlate identifiers, prefer non-reversible hashes and document why — but the simplest safe rule is: **do not store secrets at all**.

## Intro video skip (what “video changes” means)

If you enable **Skip intro videos** in the GUI (stored as `skip_intro_videos` in config), the launcher will, when appropriate, look for Elite Dangerous movie files in typical locations such as:

- `Products\elite-dangerous-odyssey-64\Movies`
- `Products\elite-dangerous-64\Movies` (under your configured game directory)

It **renames** known intro/ident/video files by appending `.raxxla_skip` (for example, `FrontEnd0.webm` → `FrontEnd0.webm.raxxla_skip`). Disabling the option attempts to **rename them back** to their original names if the `.raxxla_skip` copy exists.

**Important:**

- This only touches those specific filenames the script lists (intro/front-end/ident/update movies as coded). It does **not** transcode video or change game graphics settings as part of this feature.
- If a file is already moved or missing, the script logs a warning and continues.
- Back up your game files if you are uncomfortable with any file renaming (Steam/Epic can usually verify/repair files, which may also restore originals).

There is **no other automatic “video pipeline”** in the current sanitized behavior: the old “performance mode” that copied ED-UP tuning files and changed Elite graphics SSAAMultiplier has been **removed** from this launcher.

## ED-UP and updates (safety stance)

- Automatic downloading/extracting/installing of third-party patcher binaries from the internet by this launcher has been **removed** in this sanitized version to reduce supply-chain and trust risks (no hardcoded external tool paths, no silent auto-install of downloaded archives).
- **The launcher never updates ED-UP automatically; any ED-UP updates are always manual.** If you use **ED-UP** or similar tools, install and update them **from their official sources** and verify downloads yourself.
- The launcher may still perform **optional preflight/update checks** for *other* components only if you configure them and choose that behavior (see `update_policy` in config). Review `RaxxlaLauncher.ps1` and related scripts before enabling anything that touches your system.

## EDMC / profiles

EDMC integration features (profile swap, sandbox helpers) operate on **local EDMC data directories** you configure. Review the scripts (`RaxxlaProfileManager.ps1`, `RaxxlaLauncher.ps1`) to understand exactly what is copied/moved. Always back up EDMC data before experimenting.

## Installation (typical)

1. Extract the package to a folder you control (avoid syncing secrets into public repos).
2. Run `Install-Raxxla.cmd` if provided, or follow `START HERE.txt`.
3. Configure `RaxxlaConfig.json` (do not commit personal versions). Use `config.template.json` as a guide for structure only — fill in **your** paths.
4. Launch via `Raxxla.cmd` / shortcuts as documented in `START HERE.txt`.

## Logs and troubleshooting

- Logs: `logs\raxxla-<date>.log` (and related files depending on features).  
- When reporting issues publicly, **redact paths, account names, and any IDs** from logs and configs.

## Contributing / auditing

If you are reviewing this code for safety:

- Search for network calls (`Invoke-WebRequest`, `Invoke-RestMethod`, `Start-Process` to updaters) and confirm they match what you expect.
- Confirm no credentials are written to disk by this project except paths you chose in local config.
- Prefer running from a read-only review first, then in a test environment.

## License

MIT — see `LICENSE`.
