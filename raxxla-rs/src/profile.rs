use anyhow::{Context, Result};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use tracing::{info, warn};

pub fn ensure_dir(p: &Path) -> Result<()> {
    std::fs::create_dir_all(p).with_context(|| format!("mkdir {}", p.display()))
}

pub fn copy_dir_recursive(src: &Path, dst: &Path) -> Result<()> {
    ensure_dir(dst)?;
    for entry in std::fs::read_dir(src).with_context(|| format!("read {}", src.display()))? {
        let entry = entry?;
        let sp = entry.path();
        let dp = dst.join(entry.file_name());
        if sp.is_dir() {
            copy_dir_recursive(&sp, &dp)?;
        } else if sp.is_file() {
            if let Some(parent) = dp.parent() { ensure_dir(parent)?; }
            std::fs::copy(&sp, &dp).with_context(|| format!("copy {}", sp.display()))?;
        }
    }
    Ok(())
}

pub fn copy_state(from_root: &Path, to_root: &Path, files: &[String], dirs: &[String]) -> Result<()> {
    ensure_dir(to_root)?;
    for name in files {
        let src = from_root.join(name);
        if src.exists() && src.is_file() {
            let dst = to_root.join(name);
            if let Some(parent) = dst.parent() { ensure_dir(parent)?; }
            std::fs::copy(&src, &dst).with_context(|| format!("copy {}", src.display()))?;
        }
    }
    for name in dirs {
        let src = from_root.join(name);
        if src.exists() && src.is_dir() {
            let dst = to_root.join(name);
            copy_dir_recursive(&src, &dst)?;
        }
    }
    Ok(())
}

fn safe_sandbox_name(name: &str) -> String {
    name.chars().map(|c| if c.is_alphanumeric() || c=='.'||c=='_'||c=='-' { c } else { '_' }).collect()
}

pub fn sandbox_localappdata_base() -> Result<PathBuf> {
    let local = std::env::var_os("LOCALAPPDATA").context("LOCALAPPDATA not set")?;
    Ok(PathBuf::from(local).join("Raxxla-Full").join("edmc-sandboxes"))
}

pub fn sandbox_paths(account_name: &str) -> Result<(PathBuf, PathBuf)> {
    let base = sandbox_localappdata_base()?;
    let safe = safe_sandbox_name(account_name);
    let local = base.join(&safe);
    let edmc = local.join("EDMarketConnector");
    Ok((local, edmc))
}

pub fn ensure_sandbox_at(sandbox_local: &Path, sandbox_edmc: &Path, profile_path: Option<&Path>, journal_dir: Option<&str>, edmc_root: Option<&Path>, files: &[String], dirs: &[String]) -> Result<()> {
    ensure_dir(sandbox_edmc)?;
    let seed_marker = sandbox_edmc.join(".raxxla-seeded");
    if !seed_marker.exists() {
        if let Some(pp) = profile_path.filter(|p| p.exists()) {
            copy_state(pp, sandbox_edmc, files, dirs)?;
        } else if let Some(live) = edmc_root.filter(|p| p.exists()) {
            copy_state(live, sandbox_edmc, files, dirs)?;
        }
        // Fresh seed: clear CAPI auth to prevent cross-account "customer id doesn't match".
        let cfg_path = sandbox_edmc.join("config.toml");
        if cfg_path.exists() {
            let text = std::fs::read_to_string(&cfg_path)?;
            let t2 = set_toml_array(&text, "cmdrs", "cmdrs = []");
            let t3 = set_toml_array(&t2, "fdev_apikeys", "fdev_apikeys = []");
            if t3 != text { atomic_write(&cfg_path, t3.as_bytes())?; }
        }
        let _ = sandbox_local; // keep for API symmetry
        atomic_write(&seed_marker, b"1")?;
    }
    // Seeded sandbox is live runtime - never overwrite from profile on launch.
    if let Some(jd) = journal_dir { let _ = set_journal_dir(&sandbox_edmc.join("config.toml"), jd); }
    Ok(())
}

pub fn ensure_sandbox(account_name: &str, profile_path: Option<&Path>, journal_dir: Option<&str>, edmc_root: Option<&Path>, files: &[String], dirs: &[String]) -> Result<(PathBuf, PathBuf)> {
    let (sandbox_local, sandbox_edmc) = sandbox_paths(account_name)?;
    ensure_sandbox_at(&sandbox_local, &sandbox_edmc, profile_path, journal_dir, edmc_root, files, dirs)?;
    Ok((sandbox_local, sandbox_edmc))
}

pub fn save_sandbox_to_profile(sandbox_edmc: &Path, profile_path: &Path, files: &[String], dirs: &[String]) -> Result<()> {
    if sandbox_edmc.exists() {
        if let Some(parent) = profile_path.parent() { ensure_dir(parent)?; }
        copy_state(sandbox_edmc, profile_path, files, dirs)?;
    }
    Ok(())
}

pub fn save_profile_from_sandbox(account_name: &str, profile_path: &Path, files: &[String], dirs: &[String]) -> Result<()> {
    let (_local, sandbox_edmc) = sandbox_paths(account_name)?;
    save_sandbox_to_profile(&sandbox_edmc, profile_path, files, dirs)
}

pub fn reset_sandbox(account_name: &str) -> Result<PathBuf> {
    let base = sandbox_localappdata_base()?;
    let (local, _edmc) = sandbox_paths(account_name)?;
    let full_base = std::fs::canonicalize(&base).unwrap_or(base.clone());
    let full_target = std::fs::canonicalize(&local).unwrap_or(local.clone());
    if !full_target.starts_with(&full_base) {
        anyhow::bail!("Refusing to reset sandbox outside {}", full_base.display());
    }
    if full_target.exists() { std::fs::remove_dir_all(&full_target)?; }
    Ok(full_target)
}

fn find_toml_array(text: &str, key: &str) -> Option<String> {
    // Find `key = [ ... ]` at line start, non-greedy to matching ]
    let needle = format!("{} =", key);
    let mut pos = 0;
    while let Some(i) = text[pos..].find(&needle) {
        let start = pos + i;
        // ensure start of line
        if start > 0 && !matches!(text.as_bytes()[start-1], b'\n' | b'\r') { pos = start + 1; continue; }
        let after = &text[start..];
        if let Some(bracket) = after.find('[') {
            // find matching closing ] at same nesting level (simple)
            let mut depth = 0i32;
            let mut end = None;
            for (j, ch) in after[bracket..].char_indices() {
                if ch == '[' { depth += 1; }
                if ch == ']' { depth -= 1; if depth == 0 { end = Some(bracket + j + 1); break; } }
            }
            if let Some(e) = end {
                let mut block = &after[..e];
                // include trailing newline
                let rest = &after[e..];
                if rest.starts_with("\r\n") { block = &after[..e+2]; }
                else if rest.starts_with('\n') { block = &after[..e+1]; }
                return Some(block.to_string());
            }
        }
        pos = start + 1;
    }
    None
}

fn set_toml_array(text: &str, key: &str, array_block: &str) -> String {
    if array_block.is_empty() { return text.to_string(); }
    let needle = format!("{} =", key);
    let mut pos = 0;
    while let Some(i) = text[pos..].find(&needle) {
        let start = pos + i;
        if start > 0 && !matches!(text.as_bytes()[start-1], b'\n' | b'\r') { pos = start + 1; continue; }
        let after = &text[start..];
        if let Some(bracket) = after.find('[') {
            let mut depth = 0i32;
            let mut end = None;
            for (j, ch) in after[bracket..].char_indices() {
                if ch == '[' { depth += 1; }
                if ch == ']' { depth -= 1; if depth == 0 { end = Some(bracket + j + 1); break; } }
            }
            if let Some(e) = end {
                let mut e2 = e;
                let rest = &after[e..];
                if rest.starts_with("\r\n") { e2 += 2; }
                else if rest.starts_with('\n') { e2 += 1; }
                let mut out = String::new();
                out.push_str(&text[..start]);
                out.push_str(array_block.trim_end_matches(&['\r','\n'][..]));
                out.push_str("\n");
                out.push_str(&after[e2..]);
                return out;
            }
        }
        pos = start + 1;
    }
    let mut out = text.to_string();
    if !out.ends_with('\n') { out.push('\n'); }
    out.push_str(array_block.trim_end_matches(&['\r','\n'][..]));
    out.push('\n');
    out
}

pub fn close_edmc_best_effort() {
    #[cfg(windows)]
    {
        use std::process::Command;
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        // Graceful then force - best effort, do not fail profile switch on EDMC close issues.
        let _ = Command::new("taskkill").args(["/IM","EDMarketConnector.exe"]).creation_flags(CREATE_NO_WINDOW).status();
        std::thread::sleep(std::time::Duration::from_secs(2));
        let _ = Command::new("taskkill").args(["/F","/IM","EDMarketConnector.exe"]).creation_flags(CREATE_NO_WINDOW).status();
    }
}

pub fn atomic_write(path: &Path, content: &[u8]) -> Result<()> {
    if let Some(parent) = path.parent() { ensure_dir(parent)?; }
    let tmp = path.with_extension(format!("tmp-{}", SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_nanos()));
    std::fs::write(&tmp, content).with_context(|| format!("write {}", tmp.display()))?;
    std::fs::rename(&tmp, path).or_else(|_| {
        std::fs::copy(&tmp, path)?;
        let _ = std::fs::remove_file(&tmp);
        Ok::<(), anyhow::Error>(())
    }).with_context(|| format!("replace {}", path.display()))?;
    Ok(())
}

fn toml_array_has_values(block: &str) -> bool {
    // crude but safe: array has content between [ ] beyond whitespace/commas/newlines
    if let Some(start) = block.find('[') {
        if let Some(end) = block.rfind(']') {
            let inner = &block[start+1..end];
            return inner.chars().any(|c| !c.is_whitespace() && c != ',');
        }
    }
    false
}

pub fn preserve_edmc_auth(source_config: &Path, target_config: &Path) -> Result<bool> {
    // Only copy CAPI auth arrays (cmdrs/fdev_apikeys) from a source that has them.
    // Never invent, clear, or overwrite with empty auth. This prevents stale profile
    // snapshots from clobbering live auth and triggering unnecessary Frontier CAPI prompts.
    if !source_config.exists() || !target_config.exists() { return Ok(false); }
    let src = std::fs::read_to_string(source_config).with_context(|| format!("read {}", source_config.display()))?;
    let dst = std::fs::read_to_string(target_config).with_context(|| format!("read {}", target_config.display()))?;
    let src_cmdrs = match find_toml_array(&src, "cmdrs") { Some(v) => v, None => return Ok(false) };
    let src_keys = match find_toml_array(&src, "fdev_apikeys") { Some(v) => v, None => return Ok(false) };
    if !toml_array_has_values(&src_cmdrs) || !toml_array_has_values(&src_keys) {
        return Ok(false);
    }
    let mut dst2 = set_toml_array(&dst, "cmdrs", &src_cmdrs);
    dst2 = set_toml_array(&dst2, "fdev_apikeys", &src_keys);
    if dst2 != dst {
        atomic_write(target_config, dst2.as_bytes())?;
        info!(src=%source_config.display(), dst=%target_config.display(), "preserved EDMC CAPI auth (cmdrs/fdev_apikeys)");
        return Ok(true);
    }
    Ok(false)
}

pub fn save_profile(profile_path: &Path, edmc_root: &Path, files: &[String], dirs: &[String]) -> Result<()> {
    copy_state(edmc_root, profile_path, files, dirs)
}

pub fn switch_profile(profile_path: &Path, edmc_root: &Path, files: &[String], dirs: &[String], journal_dir: Option<&str>) -> Result<PathBuf> {
    let ts = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs();
    let backup = std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("EliteLaunch").join("logs").join(format!("raxxla-main-backup-{}", ts));
    copy_state(edmc_root, &backup, files, dirs)?;
    if profile_path.exists() {
        copy_state(profile_path, edmc_root, files, dirs)?;
        let live_cfg = edmc_root.join("config.toml");
        let backup_cfg = backup.join("config.toml");
        let preserved = preserve_edmc_auth(&backup_cfg, &live_cfg)?;
        if !preserved { warn!(live=%live_cfg.display(), "no EDMC CAPI auth preserved from backup; live/profile may lack auth"); }
        if let Some(jd) = journal_dir { set_journal_dir(&live_cfg, jd)?; }
    }
    Ok(backup)
}

fn set_journal_dir(config_path: &Path, journal_dir: &str) -> Result<()> {
    if !config_path.exists() { return Ok(()); }
    let text = std::fs::read_to_string(config_path)?;
    let escaped = journal_dir.replace('\\', "\\\\").replace('"', "\\\"");
    let line = format!("journaldir = \"{}\"", escaped);
    let mut out = String::new();
    let mut replaced = false;
    for l in text.lines() {
        if l.trim_start().starts_with("journaldir") && l.contains('=') {
            out.push_str(&line); out.push('\n'); replaced = true;
        } else {
            out.push_str(l); out.push('\n');
        }
    }
    if !replaced { out.push_str(&line); out.push('\n'); }
    atomic_write(config_path, out.as_bytes())?;
    Ok(())
}

pub fn restore_profile(profile_path: &Path, main_backup: &Path, edmc_root: &Path, files: &[String], dirs: &[String]) -> Result<()> {
    let live_cfg = edmc_root.join("config.toml");
    let ts = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_nanos();
    let tmp_auth = std::env::temp_dir().join(format!("raxxla-edmc-auth-{}.toml", ts));
    if live_cfg.exists() { let _ = std::fs::copy(&live_cfg, &tmp_auth); }
    let result = (|| -> Result<()> {
        if profile_path.exists() {
            copy_state(edmc_root, profile_path, files, dirs)?;
        }
        if main_backup.exists() {
            copy_state(main_backup, edmc_root, files, dirs)?;
            if tmp_auth.exists() { preserve_edmc_auth(&tmp_auth, &live_cfg)?; }
            let profile_cfg = profile_path.join("config.toml");
            if profile_cfg.exists() { preserve_edmc_auth(&profile_cfg, &live_cfg)?; }
        }
        Ok(())
    })();
    let _ = std::fs::remove_file(&tmp_auth);
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn tmpdir(name: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("raxxla-rs-test-{}-{}", name, SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn preserve_auth_copies_valid_arrays() {
        let d = tmpdir("auth-copy");
        let src = d.join("src.toml");
        let dst = d.join("dst.toml");
        fs::write(&src, "cmdrs = [\"CMDR Test\"]\nfdev_apikeys = [\"key1\"]\nother = 1\n").unwrap();
        fs::write(&dst, "cmdrs = [\"CMDR Old\"]\nfdev_apikeys = [\"old\"]\nother = 2\n").unwrap();
        let changed = preserve_edmc_auth(&src, &dst).unwrap();
        assert!(changed);
        let out = fs::read_to_string(&dst).unwrap();
        assert!(out.contains("CMDR Test"));
        assert!(out.contains("key1"));
        assert!(out.contains("other = 2"));
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn preserve_auth_does_not_overwrite_with_empty_arrays() {
        let d = tmpdir("auth-empty");
        let src = d.join("src.toml");
        let dst = d.join("dst.toml");
        fs::write(&src, "cmdrs = []\nfdev_apikeys = []\n").unwrap();
        fs::write(&dst, "cmdrs = [\"CMDR Real\"]\nfdev_apikeys = [\"real\"]\n").unwrap();
        let changed = preserve_edmc_auth(&src, &dst).unwrap();
        assert!(!changed);
        let out = fs::read_to_string(&dst).unwrap();
        assert!(out.contains("CMDR Real"));
        assert!(out.contains("real"));
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn preserve_auth_noop_when_missing_keys() {
        let d = tmpdir("auth-missing");
        let src = d.join("src.toml");
        let dst = d.join("dst.toml");
        fs::write(&src, "other = 1\n").unwrap();
        fs::write(&dst, "cmdrs = [\"CMDR Real\"]\nfdev_apikeys = [\"real\"]\n").unwrap();
        let changed = preserve_edmc_auth(&src, &dst).unwrap();
        assert!(!changed);
        let out = fs::read_to_string(&dst).unwrap();
        assert!(out.contains("CMDR Real"));
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn switch_and_restore_preserve_auth_and_do_not_touch_unrelated_files() {
        let d = tmpdir("edmc-switch");
        let live = d.join("live");
        let profile = d.join("profile");
        fs::create_dir_all(&live).unwrap();
        fs::create_dir_all(&profile).unwrap();
        // live has auth and an unrelated file
        fs::write(live.join("config.toml"), "cmdrs = [\"CMDR Live\"]\nfdev_apikeys = [\"livekey\"]\njournaldir = \"C:\\\\old\"\n").unwrap();
        fs::write(live.join("unrelated.txt"), "keep me").unwrap();
        fs::write(live.join("modules.json"), "{\"live\":1}").unwrap();
        // profile has stale/empty auth
        fs::write(profile.join("config.toml"), "cmdrs = []\nfdev_apikeys = []\njournaldir = \"C:\\\\profile\"\n").unwrap();
        fs::write(profile.join("modules.json"), "{\"profile\":1}").unwrap();

        let files = vec!["config.toml".to_string(), "modules.json".to_string()];
        let dirs: Vec<String> = vec![];
        let backup = switch_profile(&profile, &live, &files, &dirs, Some("C:\\new")).unwrap();
        let live_cfg = fs::read_to_string(live.join("config.toml")).unwrap();
        assert!(live_cfg.contains("CMDR Live"), "live auth should be preserved");
        assert!(live_cfg.contains("livekey"));
        assert!(live_cfg.contains("C:\\\\new") || live_cfg.contains("C:\\new"));
        // unrelated file untouched
        assert_eq!(fs::read_to_string(live.join("unrelated.txt")).unwrap(), "keep me");
        // modules.json came from profile
        assert!(fs::read_to_string(live.join("modules.json")).unwrap().contains("profile"));

        // simulate fresh auth during session
        fs::write(live.join("config.toml"), "cmdrs = [\"CMDR Fresh\"]\nfdev_apikeys = [\"fresh\"]\njournaldir = \"C:\\\\new\"\n").unwrap();
        restore_profile(&profile, &backup, &live, &files, &dirs).unwrap();
        let restored = fs::read_to_string(live.join("config.toml")).unwrap();
        assert!(restored.contains("CMDR Fresh"), "fresh session auth should be preserved on restore");
        assert!(restored.contains("fresh"));
        assert_eq!(fs::read_to_string(live.join("unrelated.txt")).unwrap(), "keep me");
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn sandbox_fresh_seed_clears_auth_and_does_not_overwrite_on_next_ensure() {
        let d = tmpdir("sandbox-seed");
        let profile = d.join("profile");
        let sandbox_local = d.join("sb");
        let sandbox_edmc = sandbox_local.join("EDMarketConnector");
        fs::create_dir_all(&profile).unwrap();
        fs::write(profile.join("config.toml"), "cmdrs = [\"CMDR Profile\"]\nfdev_apikeys = [\"pkey\"]\njournaldir = \"C:\\\\old\"\n").unwrap();
        fs::write(profile.join("modules.json"), "{\"from\":\"profile\"}\n").unwrap();
        let files = vec!["config.toml".into(), "modules.json".into()];
        let dirs: Vec<String> = vec![];

        ensure_sandbox_at(&sandbox_local, &sandbox_edmc, Some(&profile), Some("C:\\new"), None, &files, &dirs).unwrap();
        let cfg = fs::read_to_string(sandbox_edmc.join("config.toml")).unwrap();
        assert!(cfg.contains("cmdrs = []"), "fresh seed must clear cmdrs");
        assert!(cfg.contains("fdev_apikeys = []"), "fresh seed must clear fdev_apikeys");
        assert!(cfg.contains("C:\\\\new") || cfg.contains("C:\\new"));

        // Simulate login/auth written to sandbox, and profile changed externally.
        fs::write(sandbox_edmc.join("config.toml"), "cmdrs = [\"CMDR Fresh\"]\nfdev_apikeys = [\"fresh\"]\njournaldir = \"C:\\\\new\"\n").unwrap();
        fs::write(profile.join("modules.json"), "{\"from\":\"profile2\"}\n").unwrap();
        ensure_sandbox_at(&sandbox_local, &sandbox_edmc, Some(&profile), Some("C:\\new"), None, &files, &dirs).unwrap();
        let cfg2 = fs::read_to_string(sandbox_edmc.join("config.toml")).unwrap();
        assert!(cfg2.contains("CMDR Fresh"), "seeded sandbox must not be overwritten on next ensure");
        let mods = fs::read_to_string(sandbox_edmc.join("modules.json")).unwrap();
        assert!(mods.contains("profile"), "runtime sandbox files should remain unless explicitly saved/reset");
        let _ = fs::remove_dir_all(d);
    }

    #[test]
    fn save_sandbox_to_profile_copies_runtime_state() {
        let d = tmpdir("sandbox-save");
        let profile = d.join("profile");
        let sandbox_edmc = d.join("sb").join("EDMarketConnector");
        fs::create_dir_all(&sandbox_edmc).unwrap();
        fs::write(sandbox_edmc.join("config.toml"), "cmdrs = [\"CMDR Fresh\"]\nfdev_apikeys = [\"fresh\"]\n").unwrap();
        fs::write(sandbox_edmc.join("modules.json"), "{\"from\":\"sandbox\"}\n").unwrap();
        let files = vec!["config.toml".into(), "modules.json".into()];
        let dirs: Vec<String> = vec![];
        save_sandbox_to_profile(&sandbox_edmc, &profile, &files, &dirs).unwrap();
        let cfg = fs::read_to_string(profile.join("config.toml")).unwrap();
        assert!(cfg.contains("CMDR Fresh"));
        assert!(fs::read_to_string(profile.join("modules.json")).unwrap().contains("sandbox"));
        let _ = fs::remove_dir_all(d);
    }
}
