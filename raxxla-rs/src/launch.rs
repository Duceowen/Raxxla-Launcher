use anyhow::{Context, Result};
use std::path::Path;
use std::process::{Child, Command};
use std::time::{Duration, Instant};
use tracing::{info, warn};

#[cfg(windows)]
use std::os::windows::process::CommandExt;
#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x08000000;

const GAME_PROCS: &[&str] = &["elitedangerous64.exe", "edlaunch.exe", "minedlauncher.exe"];

#[cfg(windows)]
pub fn any_game_process_running() -> Result<bool> {
    use std::ffi::OsString;
    use std::os::windows::ffi::OsStringExt;
    use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
    };

    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap == INVALID_HANDLE_VALUE {
            anyhow::bail!("CreateToolhelp32Snapshot failed");
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        let mut ok = Process32FirstW(snap, &mut entry);
        let mut found = false;
        while ok != 0 {
            let len = entry.szExeFile.iter().position(|&c| c == 0).unwrap_or(entry.szExeFile.len());
            let name = OsString::from_wide(&entry.szExeFile[..len]).to_string_lossy().to_lowercase();
            if GAME_PROCS.iter().any(|p| *p == name) {
                found = true;
                break;
            }
            ok = Process32NextW(snap, &mut entry);
        }
        CloseHandle(snap);
        Ok(found)
    }
}

#[cfg(not(windows))]
pub fn any_game_process_running() -> Result<bool> {
    Ok(false)
}

pub fn spawn_hidden(exe: &Path, args: &str, workdir: Option<&Path>) -> Result<Child> {
    let mut cmd = Command::new(exe);
    if !args.trim().is_empty() {
        cmd.args(split_args(args));
    }
    if let Some(dir) = workdir {
        cmd.current_dir(dir);
    }
    #[cfg(windows)]
    cmd.creation_flags(CREATE_NO_WINDOW);
    let child = cmd.spawn().with_context(|| format!("failed to spawn {}", exe.display()))?;
    Ok(child)
}

fn split_args(args: &str) -> Vec<String> {
    // Simple whitespace split is enough for our known launcher args (/steam /edo /autorun /autoquit).
    // We can replace with proper shell-style parsing if needed.
    args.split_whitespace().map(|s| s.to_string()).collect()
}

pub fn wait_for_game_process(timeout: Duration, poll: Duration) -> Result<bool> {
    let start = Instant::now();
    while start.elapsed() < timeout {
        if any_game_process_running()? {
            return Ok(true);
        }
        std::thread::sleep(poll);
    }
    Ok(false)
}

#[cfg(windows)]
pub fn pid_running(pid: u32) -> bool {
    use windows_sys::Win32::Foundation::{CloseHandle, STILL_ACTIVE};
    use windows_sys::Win32::System::Threading::{GetExitCodeProcess, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION};
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if h.is_null() { return false; }
        let mut code: u32 = 0;
        let ok = GetExitCodeProcess(h, &mut code);
        CloseHandle(h);
        ok != 0 && code == STILL_ACTIVE as u32
    }
}

#[cfg(not(windows))]
pub fn pid_running(_pid: u32) -> bool { false }

pub fn quick_launch(
    exe: &Path,
    args: &str,
    timeout: Duration,
    supervisor: Option<&crate::supervisor::Supervisor>,
) -> Result<()> {
    if any_game_process_running()? {
        info!("game/launcher already running; nothing to do");
        return Ok(());
    }
    let workdir = exe.parent();
    info!(exe=%exe.display(), args=%args, "launching");
    let child = spawn_hidden(exe, args, workdir)?;
    info!(pid=child.id(), "spawned");
    if let Some(sup) = supervisor {
        if let Err(e) = sup.track(&child) {
            warn!(error=%e, "failed to track process in job object");
        }
    }
    // MinEdLauncher may be short-lived with /autoquit; we care that the game appears.
    let appeared = wait_for_game_process(timeout, Duration::from_secs(1))?;
    if appeared {
        info!("game/launcher process observed");
    } else {
        warn!("no game/launcher process observed within {:?}", timeout);
    }
    Ok(())
}
