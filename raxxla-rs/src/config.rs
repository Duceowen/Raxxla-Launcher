use anyhow::{Context, Result};
use serde::Deserialize;
use std::path::{Path, PathBuf};

#[derive(Debug, Deserialize, Clone, Default)]
pub struct RaxxlaConfig {
    #[serde(default)]
    pub settings: Settings,
    #[serde(default)]
    pub accounts: Vec<Account>,
    #[serde(default)]
    pub tools: Vec<Tool>,
}

#[derive(Debug, Deserialize, Clone, Default)]
pub struct Settings {
    pub launcher_exe: Option<String>,
    pub launcher_args: Option<String>,
    pub game_dir: Option<String>,
    pub edmc_root: Option<String>,
    pub edmc_exe: Option<String>,
    #[serde(default)]
    pub edmc_files: Vec<String>,
    #[serde(default)]
    pub edmc_dirs: Vec<String>,
    pub elite_config: Option<String>,
    pub update_policy: Option<String>,
    pub default_preset: Option<String>,
    pub obs_scene: Option<String>,
    pub obs_scene_collection: Option<String>,
    #[serde(default)]
    pub selected_tools: Vec<String>,
    pub edmc_sandbox_mode: Option<bool>,
}

#[derive(Debug, Deserialize, Clone, Default)]
pub struct Account {
    pub name: Option<String>,
    pub store: Option<String>,
    pub launcher: Option<String>,
    pub arguments: Option<String>,
    pub edmc_profile: Option<String>,
    pub journal_dir: Option<String>,
    pub control: Option<String>,
}

#[derive(Debug, Deserialize, Clone, Default)]
pub struct Tool {
    pub name: Option<String>,
    #[serde(rename = "type")]
    pub tool_type: Option<String>,
    pub path: Option<String>,
    pub args: Option<String>,
    pub workdir: Option<String>,
    pub url: Option<String>,
}

impl RaxxlaConfig {
    pub fn load(path: &Path) -> Result<Self> {
        let raw = std::fs::read_to_string(path)
            .with_context(|| format!("failed to read config {}", path.display()))?;
        let raw = raw.strip_prefix('\u{feff}').unwrap_or(&raw);
        let cfg: Self = serde_json::from_str(raw)
            .with_context(|| format!("failed to parse config {}", path.display()))?;
        Ok(cfg)
    }

    pub fn resolve_account(&self, account_name: Option<&str>) -> Option<&Account> {
        if let Some(name) = account_name {
            self.accounts.iter().find(|a| a.name.as_deref() == Some(name))
        } else {
            self.accounts.first()
        }
    }

    pub fn resolve_game_target(&self, account_name: Option<&str>) -> Result<(PathBuf, String)> {
        if let Some(acct) = self.resolve_account(account_name) {
            if let Some(launcher) = &acct.launcher {
                let args = acct.arguments.clone().unwrap_or_default();
                return Ok((PathBuf::from(launcher), args));
            }
            if account_name.is_some() {
                anyhow::bail!("account '{}' missing launcher", account_name.unwrap());
            }
        } else if account_name.is_some() {
            anyhow::bail!("account '{}' not found", account_name.unwrap());
        }
        let launcher = self
            .settings
            .launcher_exe
            .clone()
            .context("settings.launcher_exe missing in config")?;
        let args = self.settings.launcher_args.clone().unwrap_or_default();
        Ok((PathBuf::from(launcher), args))
    }

    pub fn edmc_files_or_default(&self) -> Vec<String> {
        if self.settings.edmc_files.is_empty() {
            vec!["config.toml".into(),"eddn_queue-v1.db".into(),"master_plugin_list.json".into(),"modules.json".into(),"ships.json".into(),"edmcoverlay.log".into()]
        } else { self.settings.edmc_files.clone() }
    }
    pub fn edmc_dirs_or_default(&self) -> Vec<String> {
        if self.settings.edmc_dirs.is_empty() {
            vec!["plugins".into(),"logs".into(),"FDevIDs".into()]
        } else { self.settings.edmc_dirs.clone() }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn load_accepts_utf8_bom() {
        let dir = std::env::temp_dir().join(format!("raxxla-cfg-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("RaxxlaConfig.json");
        let json = "{\"settings\":{\"launcher_exe\":\"X\"},\"accounts\":[]}";
        let mut bytes = vec![0xEF, 0xBB, 0xBF];
        bytes.extend_from_slice(json.as_bytes());
        fs::write(&path, bytes).unwrap();
        let cfg = RaxxlaConfig::load(&path).unwrap();
        assert_eq!(cfg.settings.launcher_exe.as_deref(), Some("X"));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn load_reads_obs_settings() {
        let dir = std::env::temp_dir().join(format!("raxxla-cfg-obs-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("RaxxlaConfig.json");
        let json = r#"{"settings":{"obs_scene":"Elite","obs_scene_collection":"VR"},"accounts":[]}"#;
        fs::write(&path, json).unwrap();
        let cfg = RaxxlaConfig::load(&path).unwrap();
        assert_eq!(cfg.settings.obs_scene.as_deref(), Some("Elite"));
        assert_eq!(cfg.settings.obs_scene_collection.as_deref(), Some("VR"));
        let _ = fs::remove_dir_all(dir);
    }
}
