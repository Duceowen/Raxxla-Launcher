mod config;
mod launch;
mod supervisor;
mod binds;
mod detect;
mod profile;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::time::Duration;
use tracing::{info, warn};

fn sha256_hex(path: &Path) -> Result<String> {
    let bytes = std::fs::read(path).with_context(|| format!("read {}", path.display()))?;
    let mut h = Sha256::new();
    h.update(&bytes);
    let out = h.finalize();
    Ok(out.iter().map(|b| format!("{:02X}", b)).collect())
}

fn now_iso_like() -> String {
    // simple UTC-ish timestamp without extra deps; good enough for state metadata
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs();
    format!("{}", secs)
}

#[derive(Parser, Debug)]
#[command(name = "raxxla-launcher", version, about = "Fast Raxxla launcher core (Rust)")]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand, Debug)]
enum Commands {
    /// Launch the game using RaxxlaConfig settings
    Launch {
        /// Path to RaxxlaConfig.json. Defaults to %LOCALAPPDATA%\Raxxla-Full\RaxxlaConfig.json
        #[arg(long)]
        config: Option<PathBuf>,
        /// Account name from config.accounts
        #[arg(long)]
        account: Option<String>,
        /// Seconds to wait for a game/launcher process to appear
        #[arg(long, default_value_t = 90)]
        timeout_secs: u64,
        /// Print resolved target but do not launch
        #[arg(long)]
        dry_run: bool,
    },
    /// Full Raxxla flow: prepare binds, switch EDMC profile, launch, watch/restore
    Run {
        #[arg(long)]
        config: PathBuf,
        #[arg(long)]
        elite_config: Option<PathBuf>,
        #[arg(long)]
        account: Option<String>,
        #[arg(long, default_value = "Auto")]
        controller: String,
        #[arg(long, default_value_t = 90)]
        timeout_secs: u64,
        #[arg(long, default_value_t = 1)]
        instances: u32,
        #[arg(long)]
        dry_run: bool,
        #[arg(long)]
        no_profile: bool,
    },
    /// Check whether a game/launcher process is currently running
    Detect,
    /// Detect controller state (XInput + Steam log heuristic)
    DetectController {
        /// Max age in seconds for Steam connect/RSSI evidence
        #[arg(long, default_value_t = 120)]
        max_age_secs: i64,
    },
    /// Watch PIDs and/or game exit, then restore/save EDMC profile
    Watch {
        #[arg(long, value_delimiter = ',')]
        pids: Vec<u32>,
        #[arg(long)]
        profile_path: PathBuf,
        #[arg(long)]
        main_backup: Option<PathBuf>,
        #[arg(long)]
        sandbox_edmc_root: Option<PathBuf>,
        #[arg(long)]
        config: Option<PathBuf>,
        #[arg(long, default_value_t = false)]
        wait_for_game_exit: bool,
        #[arg(long, default_value_t = false)]
        restart_edmc: bool,
    },
    /// Detect controller, select variant, merge binds (parity with EliteLaunch.ps1)
    Prepare {
        /// Path to EliteLaunch config.json
        #[arg(long)]
        config: PathBuf,
        /// Path to state.json (defaults next to config)
        #[arg(long)]
        state: Option<PathBuf>,
        /// Force controller mode: Auto, Pad, Sticks, KeyboardMouse
        #[arg(long, default_value = "Auto")]
        controller: String,
        #[arg(long, default_value_t = false)]
        dry_run: bool,
    },
    /// Merge Elite Dangerous bind files (parity port of EliteLaunch merge logic)
    BindsMerge {
        /// Live/source binds XML
        #[arg(long)]
        source: PathBuf,
        /// Other variant binds XML
        #[arg(long)]
        other: PathBuf,
        /// Previous source/master binds XML
        #[arg(long)]
        previous: PathBuf,
        /// Output merged XML path
        #[arg(long)]
        out: PathBuf,
    },
}

fn default_config_path() -> Result<PathBuf> {
    let local = std::env::var_os("LOCALAPPDATA").context("LOCALAPPDATA not set")?;
    Ok(PathBuf::from(local).join("Raxxla-Full").join("RaxxlaConfig.json"))
}


fn prepare_elite_binds(config_path: &Path, state_path: Option<&Path>, controller: &str, dry_run: bool) -> Result<String> {
    #[allow(non_snake_case)]
    #[derive(serde::Deserialize)]
    struct EliteCfg { LiveBindings: String, PadVariant: String, SticksVariant: String, #[serde(default)] VariantSpecificBlocks: Vec<String> }
    #[allow(non_snake_case)]
    #[derive(serde::Deserialize, serde::Serialize, Default)]
    struct State { LastInstalled: Option<String>, InstalledHash: Option<String>, #[serde(default)] ProtectedBlocks: Vec<String> }
    let cfg_raw = std::fs::read_to_string(config_path).with_context(|| format!("read {}", config_path.display()))?;
    let cfg: EliteCfg = serde_json::from_str(cfg_raw.strip_prefix('\u{feff}').unwrap_or(&cfg_raw))?;
    let state_path = state_path.map(PathBuf::from).unwrap_or_else(|| config_path.parent().unwrap_or(Path::new(".")).join("state.json"));
    let st: State = if state_path.exists() {
        let st_raw = std::fs::read_to_string(&state_path)?;
        serde_json::from_str(st_raw.strip_prefix('\u{feff}').unwrap_or(&st_raw))?
    } else { State::default() };

    let det = detect::detect_controller(120);
    let chosen = match controller {
        "Pad" | "Sticks" | "KeyboardMouse" => controller.to_string(),
        _ => if det.connected { "Pad".to_string() } else { "Sticks".to_string() },
    };
    info!(chosen=%chosen, connected=det.connected, reason=%det.reason, "controller selected");
    if chosen == "KeyboardMouse" {
        return Ok(chosen);
    }

    let live_path = PathBuf::from(&cfg.LiveBindings);
    let pad_path = PathBuf::from(&cfg.PadVariant);
    let sticks_path = PathBuf::from(&cfg.SticksVariant);
    let live_xml = std::fs::read_to_string(&live_path).with_context(|| format!("read {}", live_path.display()))?;
    let _pad_xml = std::fs::read_to_string(&pad_path).with_context(|| format!("read {}", pad_path.display()))?;
    let _sticks_xml = std::fs::read_to_string(&sticks_path).with_context(|| format!("read {}", sticks_path.display()))?;

    let live_hash = sha256_hex(&live_path)?;
    let pad_hash = sha256_hex(&pad_path)?;
    let sticks_hash = sha256_hex(&sticks_path)?;
    let prev_name = if let Some(ref li) = st.LastInstalled {
        if li == "Pad" || li == "Sticks" { li.clone() } else { anyhow::bail!("Invalid marker variant: {}", li); }
    } else if live_hash == pad_hash {
        info!("bootstrapping state: live matches Pad"); "Pad".to_string()
    } else if live_hash == sticks_hash {
        info!("bootstrapping state: live matches Sticks"); "Sticks".to_string()
    } else {
        anyhow::bail!("Variant marker missing and live binds do not match Pad or Sticks masters; refusing to guess.");
    };

    let prev_path = if prev_name == "Pad" { &pad_path } else { &sticks_path };
    let other_name = if prev_name == "Pad" { "Sticks" } else { "Pad" };
    let other_path = if prev_name == "Pad" { &sticks_path } else { &pad_path };
    let prev_xml_before_import = std::fs::read_to_string(prev_path)?;
    let prev_hash = sha256_hex(prev_path)?;
    if prev_hash != live_hash {
        info!(prev=%prev_name, "live differs from previous master; importing live edits");
        if !dry_run {
            let _ = std::fs::copy(prev_path, prev_path.with_extension("bak"));
            profile::atomic_write(prev_path, live_xml.as_bytes())?;
        }
    }

    let other_xml = std::fs::read_to_string(other_path)?;
    let res = binds::merge_common(&live_xml, &other_xml, &prev_xml_before_import, &cfg.VariantSpecificBlocks, &st.ProtectedBlocks)?;
    let other_norm = binds::normalized_xml(&xmltree::Element::parse(other_xml.as_bytes())?)?;
    if res.merged_xml != other_norm {
        info!(other=%other_name, "propagating common blocks into other master");
        if !dry_run {
            let _ = std::fs::copy(other_path, other_path.with_extension("bak"));
            profile::atomic_write(other_path, res.merged_xml.as_bytes())?;
        }
    }

    let chosen_path = if chosen == "Pad" { &pad_path } else { &sticks_path };
    let chosen_xml = std::fs::read_to_string(chosen_path)?;
    binds::assert_variant(&chosen_xml, &chosen)?;

    let live_hash_now = sha256_hex(&live_path)?;
    if live_hash_now != live_hash {
        anyhow::bail!("Live bindings changed during sync; refusing to overwrite.");
    }
    let chosen_hash = sha256_hex(chosen_path)?;
    if !dry_run {
        if chosen_hash != live_hash_now {
            let _ = std::fs::copy(&live_path, live_path.with_extension("bak"));
            profile::atomic_write(&live_path, chosen_xml.as_bytes())?;
        }
        let verify_hash = sha256_hex(&live_path)?;
        if verify_hash != chosen_hash {
            anyhow::bail!("Installed file failed hash verification.");
        }
        let new_state = serde_json::json!({
            "LastInstalled": chosen,
            "InstalledHash": chosen_hash,
            "Updated": now_iso_like(),
            "ProtectedBlocks": res.protected_blocks
        });
        profile::atomic_write(&state_path, serde_json::to_string_pretty(&new_state)?.as_bytes())?;
    }
    Ok(chosen)
}
fn enforce_edup_edhm_chain(game_dir: Option<&Path>) {
    let Some(gd) = game_dir.filter(|p| p.exists()) else { return; };
    let edhm_dll = gd.join("d3d11_edhm.dll");
    if !edhm_dll.exists() { return; }
    let mut targets: Vec<PathBuf> = Vec::new();
    for n in ["edup.ini", "edvr.ini", "edup-flat.ini"] { let p = gd.join(n); if p.exists() { targets.push(p); } }
    if let Some(local) = std::env::var_os("LOCALAPPDATA").map(PathBuf::from) {
        let edup = local.join("EDUP");
        if let Ok(rd) = std::fs::read_dir(&edup) {
            for e in rd.flatten() {
                if e.path().is_dir() {
                    for n in ["edup.ini", "edup-flat.ini", "edvr.ini"] { let p = e.path().join(n); if p.exists() { targets.push(p); } }
                }
            }
        }
    }
    targets.sort(); targets.dedup();
    for p in targets {
        let Ok(text) = std::fs::read_to_string(&p) else { continue; };
        let mut changed = false;
        let mut out = String::new();
        let mut found = false;
        for line in text.lines() {
            let t = line.trim_start();
            if t.to_ascii_lowercase().starts_with("real_dll") && t.contains('=') {
                found = true;
                if t != "real_dll = d3d11_edhm.dll" { out.push_str("real_dll = d3d11_edhm.dll"); changed = true; }
                else { out.push_str(line); }
            } else {
                out.push_str(line);
            }
            out.push('\n');
        }
        if !found || !changed { continue; }
        let _ = std::fs::metadata(&p).map(|m| { let mut perm = m.permissions(); perm.set_readonly(false); let _ = std::fs::set_permissions(&p, perm); });
        if std::fs::write(&p, out).is_ok() { info!(path=%p.display(), "enforced ED-UP EDHM chain"); }
    }
}

fn vr_running() -> bool {
    #[cfg(windows)]
    {
        std::process::Command::new("tasklist").args(["/NH"]).output().ok()
            .map(|o| { let s = String::from_utf8_lossy(&o.stdout).to_lowercase(); s.contains("vrserver.exe") || s.contains("vrmonitor.exe") })
            .unwrap_or(false)
    }
    #[cfg(not(windows))] { false }
}

fn set_modern_overlay_standalone(enabled: bool) {
    let token = if enabled { "true" } else { "false" };
    let local = match std::env::var_os("LOCALAPPDATA").map(PathBuf::from) { Some(p) => p, None => return };
    let json_path = local.join("EDMarketConnector").join("plugins").join("ModernOverlay").join("overlay_settings.json");
    if let Ok(raw) = std::fs::read_to_string(&json_path) {
        let needle = "\"standalone_mode\"";
        if let Some(pos) = raw.find(needle) {
            let after = &raw[pos..];
            if let Some(colon) = after.find(':') {
                let rest = &after[colon+1..];
                let trimmed = rest.trim_start();
                let cur = if trimmed.starts_with("true") { Some("true") } else if trimmed.starts_with("false") { Some("false") } else { None };
                if let Some(c) = cur {
                    if c != token {
                        let start = pos + colon + 1 + (rest.len() - trimmed.len());
                        let mut out = String::new();
                        out.push_str(&raw[..start]);
                        out.push_str(token);
                        out.push_str(&trimmed[c.len()..]);
                        let _ = std::fs::write(&json_path, out);
                    }
                }
            }
        }
    }
    let toml_path = local.join("EDMarketConnector").join("config.toml");
    if let Ok(raw) = std::fs::read_to_string(&toml_path) {
        let key = "edmc_modern_overlay.standalone_mode";
        let mut out = String::new();
        let mut replaced = false;
        for line in raw.lines() {
            let t = line.trim();
            if t.starts_with(key) || t.starts_with(&format!("\"{}\"", key)) {
                out.push_str(&format!("\"{}\" = {}", key, token)); out.push('\n'); replaced = true;
            } else { out.push_str(line); out.push('\n'); }
        }
        if !replaced { out.push_str(&format!("\"{}\" = {}\n", key, token)); }
        if out != raw && out != format!("{}\n", raw) { let _ = std::fs::write(&toml_path, out); }
    }
}

fn obs_crash_recovery_best_effort() {
    #[cfg(windows)]
    {
        let script = r#"Start-Sleep -Seconds 4; try { Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes; $obs=@(Get-Process -Name obs64 -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -match 'Crash Detected|Error' }); if($obs.Count){ $root=[System.Windows.Automation.AutomationElement]::FromHandle($obs[0].MainWindowHandle); $cond=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty,'Run in Normal Mode'); $btn=$root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$cond); if($btn){ $btn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() } } } catch {}"#;
        let _ = std::process::Command::new("powershell")
            .args(["-NoProfile","-ExecutionPolicy","Bypass","-WindowStyle","Hidden","-Command", script])
            .spawn();
    }
}

fn launch_configured_tools(rcfg: &config::RaxxlaConfig, dry_run: bool, edmc_sandbox_local: Option<&Path>) -> Result<()> {
    let selected = &rcfg.settings.selected_tools;
    if selected.is_empty() { return Ok(()); }
    for name in selected {
        let tool = match rcfg.tools.iter().find(|t| t.name.as_deref() == Some(name.as_str())) { Some(t) => t, None => { warn!(tool=%name, "tool not configured"); continue; } };
        let ttype = tool.tool_type.as_deref().unwrap_or("exe").to_lowercase();
        let path_s = tool.path.as_deref().unwrap_or("").trim();
        let mut args_s = tool.args.as_deref().unwrap_or("").trim().to_string();
        let workdir = tool.workdir.as_deref().unwrap_or("").trim();
        if ttype == "url" {
            let url = tool.url.as_deref().unwrap_or("").trim();
            if url.is_empty() { warn!(tool=%name, "url missing"); continue; }
            if dry_run { println!("tool={} type=url url={}", name, url); continue; }
            #[cfg(windows)]
            let _ = std::process::Command::new("cmd").args(["/C", "start", "", url]).spawn();
            info!(tool=%name, url=%url, "opened url tool");
            continue;
        }
        if matches!(ttype.as_str(), "install" | "update") {
            if path_s.is_empty() { warn!(tool=%name, "installer path missing"); continue; }
            let p = PathBuf::from(path_s);
            if !p.exists() { warn!(tool=%name, path=%path_s, "installer missing"); continue; }
            if dry_run { println!("tool={} type={} path={}", name, ttype, p.display()); continue; }
            #[cfg(windows)]
            {
                let ext = p.extension().and_then(|s| s.to_str()).unwrap_or("").to_lowercase();
                let mut cmd = if ext == "ps1" {
                    let mut c = std::process::Command::new("powershell");
                    c.args(["-NoProfile","-ExecutionPolicy","Bypass","-File"]).arg(&p);
                    c
                } else {
                    std::process::Command::new(&p)
                };
                let wd = if !workdir.is_empty() { PathBuf::from(workdir) } else { p.parent().map(|x| x.to_path_buf()).unwrap_or_else(|| PathBuf::from(".")) };
                cmd.current_dir(wd);
                match cmd.spawn() { Ok(_) => info!(tool=%name, r#type=%ttype, "launched installer/update"), Err(e) => warn!(tool=%name, error=%e, "installer/update failed") }
            }
            continue;
        }
        if path_s.is_empty() { warn!(tool=%name, "missing path"); continue; }
        let exe_p = PathBuf::from(path_s);
        if !exe_p.exists() { warn!(tool=%name, path=%path_s, "missing executable"); continue; }

        if name.eq_ignore_ascii_case("OBS") {
            if let Some(sc) = rcfg.settings.obs_scene_collection.as_deref().filter(|s| !s.is_empty()) {
                if !args_s.to_lowercase().contains("--collection") { args_s = format!("{} --collection \"{}\"", args_s, sc.replace('"', "")).trim().to_string(); }
            }
            if let Some(s) = rcfg.settings.obs_scene.as_deref().filter(|s| !s.is_empty()) {
                if !args_s.to_lowercase().contains("--scene") { args_s = format!("{} --scene \"{}\"", args_s, s.replace('"', "")).trim().to_string(); }
            }
        }

        let proc_name = exe_p.file_stem().and_then(|s| s.to_str()).unwrap_or("");
        if !proc_name.is_empty() {
            let already = std::process::Command::new("tasklist")
                .args(["/FI", &format!("IMAGENAME eq {}.exe", proc_name), "/NH"])
                .output()
                .ok()
                .map(|o| String::from_utf8_lossy(&o.stdout).to_lowercase().contains(&format!("{}.exe", proc_name.to_lowercase())))
                .unwrap_or(false);
            if already { info!(tool=%name, "already running; skipped"); continue; }
        }

        let edmc_sandboxed = name.eq_ignore_ascii_case("EDMC") && edmc_sandbox_local.is_some();
        if dry_run {
            if edmc_sandboxed { println!("tool={} exe={} args={} workdir={} sandbox_localappdata={}", name, exe_p.display(), args_s, workdir, edmc_sandbox_local.unwrap().display()); }
            else { println!("tool={} exe={} args={} workdir={}", name, exe_p.display(), args_s, workdir); }
            continue;
        }

        let mut cmd = std::process::Command::new(&exe_p);
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            if !args_s.is_empty() { cmd.raw_arg(&args_s); }
        }
        #[cfg(not(windows))]
        {
            if !args_s.is_empty() { cmd.args(args_s.split_whitespace()); }
        }
        let wd = if !workdir.is_empty() { PathBuf::from(workdir) } else { exe_p.parent().map(|p| p.to_path_buf()).unwrap_or_else(|| PathBuf::from(".")) };
        cmd.current_dir(wd);
        if edmc_sandboxed { cmd.env("LOCALAPPDATA", edmc_sandbox_local.unwrap()); }
        match cmd.spawn() {
            Ok(c) => {
                info!(tool=%name, pid=c.id(), sandboxed=edmc_sandboxed, "started tool");
                if name.eq_ignore_ascii_case("OBS") { obs_crash_recovery_best_effort(); }
            }
            Err(e) => warn!(tool=%name, error=%e, "failed to start tool"),
        }
    }
    Ok(())
}

fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .with_target(false)
        .init();

    let cli = Cli::parse();
    match cli.command {
        Commands::Run { config, elite_config, account, controller, timeout_secs, instances, dry_run, no_profile } => {
            let rcfg = config::RaxxlaConfig::load(&config)?;
            let acct = rcfg.resolve_account(account.as_deref()).cloned();
            let acct_name = acct.as_ref().and_then(|a| a.name.clone()).unwrap_or_else(|| "default".into());
            info!(account=%acct_name, "run start");
            enforce_edup_edhm_chain(rcfg.settings.game_dir.as_ref().map(Path::new));
            let vr = vr_running();
            set_modern_overlay_standalone(vr);

            // Resolve elite config path
            let elite_path = elite_config
                .or_else(|| rcfg.settings.elite_config.as_ref().map(PathBuf::from))
                .or_else(|| config.parent().map(|p| p.join("config.json")));
            if let Some(ref ep) = elite_path {
                if ep.exists() {
                    info!(elite=%ep.display(), "preparing binds");
                    let _chosen = prepare_elite_binds(ep, None, &controller, dry_run)?;
                }
            }

            // EDMC profile switch / sandbox
            let mut main_backup: Option<PathBuf> = None;
            let mut sandbox_local: Option<PathBuf> = None;
            let mut sandbox_edmc: Option<PathBuf> = None;
            let edmc_root = rcfg.settings.edmc_root.as_ref().map(PathBuf::from).or_else(|| std::env::var_os("LOCALAPPDATA").map(|p| PathBuf::from(p).join("EDMarketConnector")));
            let profile_path = acct.as_ref().and_then(|a| a.edmc_profile.as_ref()).map(PathBuf::from);
            let sandbox_mode = rcfg.settings.edmc_sandbox_mode.unwrap_or(true);
            if !no_profile {
                let files = rcfg.edmc_files_or_default();
                let dirs = rcfg.edmc_dirs_or_default();
                let journal = acct.as_ref().and_then(|a| a.journal_dir.as_deref());
                if sandbox_mode {
                    if let Some(pp) = &profile_path {
                        if dry_run {
                            info!("dry-run: would ensure EDMC sandbox");
                        } else {
                            profile::close_edmc_best_effort();
                            let (sl, se) = profile::ensure_sandbox(&acct_name, Some(pp.as_path()), journal, edmc_root.as_deref(), &files, &dirs)?;
                            info!(sandbox=%se.display(), "EDMC sandbox ready");
                            sandbox_local = Some(sl);
                            sandbox_edmc = Some(se);
                        }
                    }
                } else if let (Some(er), Some(pp)) = (&edmc_root, &profile_path) {
                    if er.exists() {
                        if !dry_run {
                            profile::close_edmc_best_effort();
                            let bk = profile::switch_profile(pp, er, &files, &dirs, journal)?;
                            info!(backup=%bk.display(), "EDMC profile switched");
                            main_backup = Some(bk);
                        } else {
                            info!("dry-run: would switch EDMC profile");
                        }
                    }
                }
            }

            // Resolve launch targets (multi-copy parity: selected account first, then distinct valid targets)
            let mut targets: Vec<(String, PathBuf, String)> = Vec::new();
            let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
            let mut ordered: Vec<config::Account> = Vec::new();
            if let Some(ref a) = acct { ordered.push(a.clone()); }
            for n in rcfg.accounts.iter() { if !ordered.iter().any(|x| x.name == n.name) { ordered.push(n.clone()); } }
            for a in ordered.iter() {
                if targets.len() >= instances.max(1) as usize { break; }
                let name = a.name.clone().unwrap_or_else(|| "unknown".into());
                if seen.contains(&name) { continue; }
                if let Some(launcher) = &a.launcher {
                    let exe_p = PathBuf::from(launcher);
                    let is_uri = launcher.contains("://");
                    if !is_uri && !exe_p.exists() { warn!(account=%name, launcher=%launcher, "skipping invalid target"); continue; }
                    let mut args_s = a.arguments.clone().unwrap_or_default();
                    let is_mined = launcher.to_lowercase().ends_with("minedlauncher.exe");
                    let store = a.store.clone().unwrap_or_default().to_lowercase();
                    if is_mined && !args_s.to_lowercase().contains("/steam") && !args_s.to_lowercase().contains("/epic") && !args_s.to_lowercase().contains("/frontier") {
                        let flag = match store.as_str() { "steam"=>" /steam", "epic"=>" /epic", "frontier"=>" /frontier", _=>"" };
                        if !flag.is_empty() { args_s = format!("{}{}", args_s.trim(), flag).trim().to_string(); }
                    }
                    seen.insert(name.clone());
                    targets.push((name, exe_p, args_s));
                }
            }
            if targets.is_empty() {
                let (exe, args) = rcfg.resolve_game_target(account.as_deref())?;
                targets.push((acct_name.clone(), exe, args));
            }
            if dry_run {
                for (i,(n,exe,args)) in targets.iter().enumerate() { println!("target{}={} exe={} args={}", i+1, n, exe.display(), args); }
                if let Some(s) = rcfg.settings.obs_scene.as_deref().filter(|s| !s.is_empty()) { println!("obs_scene={}", s); }
                if let Some(s) = rcfg.settings.obs_scene_collection.as_deref().filter(|s| !s.is_empty()) { println!("obs_collection={}", s); }
                let dry_sb = if sandbox_mode { profile::sandbox_paths(&acct_name).ok().map(|(l,_)| l) } else { None };
                let _ = launch_configured_tools(&rcfg, true, dry_sb.as_deref());
                return Ok(());
            }
            let sup = supervisor::Supervisor::new()?;
            for (i,(n,exe,args)) in targets.iter().enumerate() {
                if i == 0 {
                    launch::quick_launch(exe, args, Duration::from_secs(timeout_secs), Some(&sup))?;
                } else {
                    info!(account=%n, exe=%exe.display(), "launching additional copy");
                    match launch::spawn_hidden(exe, args, exe.parent()) {
                        Ok(c) => { let _ = sup.track(&c); info!(pid=c.id(), "additional copy spawned"); }
                        Err(e) => warn!(error=%e, account=%n, "failed to launch additional copy"),
                    }
                    std::thread::sleep(Duration::from_secs(2));
                }
            }
            let _ = launch_configured_tools(&rcfg, false, sandbox_local.as_deref());

            // Spawn watcher for profile save/restore
            if let Some(pp) = profile_path {
                let self_exe = std::env::current_exe()?;
                let mut cmd = std::process::Command::new(self_exe);
                cmd.arg("watch").arg("--profile-path").arg(&pp).arg("--config").arg(&config).arg("--wait-for-game-exit");
                if let Some(se) = sandbox_edmc.as_ref() {
                    cmd.arg("--sandbox-edmc-root").arg(se);
                } else if let Some(bk) = main_backup.as_ref() {
                    cmd.arg("--main-backup").arg(bk);
                } else {
                    cmd.args::<[&str;0], _>([]); // no-op, but we won't spawn
                }
                let should_spawn = sandbox_edmc.is_some() || main_backup.is_some();
                if should_spawn {
                    #[cfg(windows)] {
                        use std::os::windows::process::CommandExt;
                        cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
                    }
                    match cmd.spawn() {
                        Ok(c) => info!(pid=c.id(), sandbox=sandbox_edmc.is_some(), "spawned profile watcher"),
                        Err(e) => warn!(error=%e, "failed to spawn profile watcher"),
                    }
                }
            }
        }
        Commands::Detect => {
            let running = launch::any_game_process_running()?;
            if running {
                info!("game_running=true");
                println!("running");
            } else {
                info!("game_running=false");
                println!("not_running");
            }
        }
        Commands::Launch { config, account, timeout_secs, dry_run } => {
            let config_path = match config {
                Some(p) => p,
                None => default_config_path()?,
            };
            info!(config=%config_path.display(), "loading config");
            let cfg = config::RaxxlaConfig::load(&config_path)?;
            let (exe, args) = cfg.resolve_game_target(account.as_deref())?;
            info!(exe=%exe.display(), args=%args, dry_run=dry_run, "resolved target");
            if dry_run {
                println!("exe={}", exe.display());
                println!("args={}", args);
                return Ok(());
            }
            if !exe.exists() {
                let s = exe.to_string_lossy();
                if !s.contains("://") {
                    anyhow::bail!("launcher executable not found: {}", exe.display());
                }
            }
            let sup = supervisor::Supervisor::new()?;
            launch::quick_launch(&exe, &args, Duration::from_secs(timeout_secs), Some(&sup))?;
        }
        Commands::DetectController { max_age_secs } => {
            let d = detect::detect_controller(max_age_secs);
            println!("connected={}", d.connected);
            println!("slots={:?}", d.slots);
            println!("reason={}", d.reason);
            if let Some(v) = d.last_connect { println!("last_connect={}", v); }
            if let Some(v) = d.last_disconnect { println!("last_disconnect={}", v); }
            if let Some(v) = d.last_rssi { println!("last_rssi={}", v); }
        }
        Commands::Watch { pids, profile_path, main_backup, sandbox_edmc_root, config, wait_for_game_exit, restart_edmc } => {
            let config_path = match config { Some(p) => p, None => default_config_path()? };
            let cfg = config::RaxxlaConfig::load(&config_path)?;
            let edmc_root = cfg.settings.edmc_root.as_ref().map(PathBuf::from)
                .or_else(|| std::env::var_os("LOCALAPPDATA").map(|p| PathBuf::from(p).join("EDMarketConnector")))
                .unwrap_or_else(|| PathBuf::from("EDMarketConnector"));
            let files = cfg.edmc_files_or_default();
            let dirs = cfg.edmc_dirs_or_default();
            info!(?pids, wait_for_game_exit, sandbox=%sandbox_edmc_root.is_some(), "watching for exit");
            if wait_for_game_exit {
                let start = std::time::Instant::now();
                while start.elapsed() < Duration::from_secs(120) {
                    if launch::any_game_process_running()? { break; }
                    if !pids.is_empty() && pids.iter().any(|p| launch::pid_running(*p)) { break; }
                    std::thread::sleep(Duration::from_secs(2));
                }
                loop {
                    let game_up = launch::any_game_process_running()?;
                    let pids_up = !pids.is_empty() && pids.iter().any(|p| launch::pid_running(*p));
                    if !game_up && !pids_up { break; }
                    std::thread::sleep(Duration::from_secs(3));
                }
            } else {
                loop {
                    let any = pids.iter().any(|p| launch::pid_running(*p));
                    if !any { break; }
                    std::thread::sleep(Duration::from_secs(2));
                }
            }
            if let Some(sb) = sandbox_edmc_root.as_ref() {
                profile::save_sandbox_to_profile(sb, &profile_path, &files, &dirs)?;
                info!(sandbox=%sb.display(), "sandbox profile saved");
                if restart_edmc {
                    if let Some(exe) = cfg.settings.edmc_exe.as_ref().map(PathBuf::from) {
                        if exe.exists() {
                            let mut cmd = std::process::Command::new(&exe);
                            if let Some(sb_local) = sb.parent() { cmd.env("LOCALAPPDATA", sb_local); }
                            let _ = cmd.current_dir(exe.parent().unwrap_or(Path::new("."))).spawn();
                            info!(exe=%exe.display(), "restarted sandboxed EDMC");
                        }
                    }
                }
                println!("saved-sandbox");
            } else if let Some(bk) = main_backup.as_ref() {
                profile::restore_profile(&profile_path, bk, &edmc_root, &files, &dirs)?;
                info!("profile restored");
                if restart_edmc {
                    if let Some(exe) = cfg.settings.edmc_exe.as_ref().map(PathBuf::from) {
                        if exe.exists() {
                            let _ = launch::spawn_hidden(&exe, "", exe.parent());
                            info!(exe=%exe.display(), "restarted EDMC");
                        }
                    }
                }
                println!("restored");
            } else {
                warn!("watch: neither sandbox_edmc_root nor main_backup provided; nothing to save/restore");
            }
        }
        Commands::Prepare { config, state, controller, dry_run } => {
            let chosen = prepare_elite_binds(&config, state.as_deref(), &controller, dry_run)?;
            println!("chosen={}", chosen);
            println!("dry_run={}", dry_run);
        }
        Commands::BindsMerge { source, other, previous, out } => {
            let src = std::fs::read_to_string(&source).with_context(|| format!("read {}", source.display()))?;
            let oth = std::fs::read_to_string(&other).with_context(|| format!("read {}", other.display()))?;
            let prv = std::fs::read_to_string(&previous).with_context(|| format!("read {}", previous.display()))?;
            let res = binds::merge_common(&src, &oth, &prv, &[], &[])?;
            std::fs::write(&out, res.merged_xml.as_bytes()).with_context(|| format!("write {}", out.display()))?;
            info!(out=%out.display(), protected=?res.protected_blocks, "binds merged");
            println!("merged -> {}", out.display());
        }
    }
    Ok(())
}


#[cfg(test)]
mod prepare_tests {
    use super::*;
    use std::fs;

    fn tmpdir(name: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("raxxla-prepare-{}-{}", name, std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    fn write(p: &Path, s: &str) { if let Some(parent)=p.parent(){fs::create_dir_all(parent).unwrap();} fs::write(p,s).unwrap(); }

    #[test]
    fn prepare_bootstraps_and_installs_sticks() {
        let d = tmpdir("sticks");
        let live = d.join("live.binds");
        let pad = d.join("pad.binds");
        let sticks = d.join("sticks.binds");
        let state = d.join("state.json");
        let cfg = d.join("config.json");
        let pad_xml = r#"<Root PresetName="Custom"><YawAxis><Binding Device="Keyboard" Key="Key_D" /></YawAxis><ThrottleAxis><Binding Device="GamePad" Key="Pad_RStickY" /></ThrottleAxis></Root>"#;
        let sticks_xml = r#"<Root PresetName="Custom"><YawAxis><Binding Device="Keyboard" Key="Key_D" /></YawAxis><ThrottleAxis><Binding Device="Keyboard" Key="Key_W" /></ThrottleAxis></Root>"#;
        write(&live, sticks_xml); write(&pad, pad_xml); write(&sticks, sticks_xml);
        let cfg_json = serde_json::json!({"LiveBindings":live,"PadVariant":pad,"SticksVariant":sticks,"VariantSpecificBlocks":[]});
        write(&cfg, &serde_json::to_string(&cfg_json).unwrap());
        let chosen = prepare_elite_binds(&cfg, Some(&state), "Sticks", false).unwrap();
        assert_eq!(chosen, "Sticks");
        assert!(state.exists());
        let st: serde_json::Value = serde_json::from_str(&fs::read_to_string(&state).unwrap()).unwrap();
        assert_eq!(st["LastInstalled"], "Sticks");
        assert!(st["InstalledHash"].as_str().unwrap().len() > 10);
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn prepare_keyboard_mouse_skips() {
        let d = tmpdir("kbm");
        let cfg = d.join("config.json");
        let live = d.join("live.binds"); let pad=d.join("pad.binds"); let sticks=d.join("sticks.binds");
        let base = r#"<Root PresetName="Custom"><YawAxis><Binding Device="Keyboard" Key="Key_D" /></YawAxis></Root>"#;
        write(&live, base); write(&pad, base); write(&sticks, base);
        let cfg_json = serde_json::json!({"LiveBindings":live,"PadVariant":pad,"SticksVariant":sticks,"VariantSpecificBlocks":[]});
        write(&cfg, &serde_json::to_string(&cfg_json).unwrap());
        let chosen = prepare_elite_binds(&cfg, None, "KeyboardMouse", false).unwrap();
        assert_eq!(chosen, "KeyboardMouse");
        let _ = fs::remove_dir_all(d);
    }
}
