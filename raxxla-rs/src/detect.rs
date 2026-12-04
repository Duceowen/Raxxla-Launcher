use anyhow::{Context, Result};

#[derive(Debug, Clone, Default)]
pub struct ControllerSnapshot {
    pub last_rssi: Option<i64>,
    pub last_connect: Option<i64>,
    pub last_disconnect: Option<i64>,
    pub last_write: Option<i64>,
}

#[derive(Debug, Clone)]
pub struct SessionEval {
    pub connected: bool,
    pub reason: String,
}

pub fn evaluate_controller_session(snapshot: &ControllerSnapshot, steam_start: i64, now: i64, max_age_secs: i64) -> SessionEval {
    if snapshot.last_connect.is_none() {
        return SessionEval { connected: false, reason: "No connect evidence in bounded Steam log tail".into() };
    }
    let lc = snapshot.last_connect.unwrap();
    if lc <= steam_start {
        return SessionEval { connected: false, reason: "Connect evidence is not after current Steam process start".into() };
    }
    if let Some(ld) = snapshot.last_disconnect {
        if lc <= ld {
            return SessionEval { connected: false, reason: "Disconnect is at or after newest connect evidence".into() };
        }
    }
    if now - lc > max_age_secs {
        return SessionEval { connected: false, reason: format!("Connect evidence is stale ({}s old; max {}s)", now - lc, max_age_secs) };
    }
    SessionEval { connected: true, reason: "Fresh connect evidence after current Steam start and newer than Disconnect".into() }
}

pub fn test_controller_power_off(line: &str) -> bool {
    let has_rssi = line.contains("RSSI") || line.contains("pkts");
    if !has_rssi { return false; }
    if let Some(idx) = line.find("Disconnect (") {
        return true;
    }
    false
}

pub fn parse_controller_log(text: &str) -> ControllerSnapshot {
    let mut snap = ControllerSnapshot::default();
    for line in text.lines() {
        if !line.starts_with('[') { continue; }
        // extract [yyyy-MM-dd HH:mm:ss]
        let end_bracket = match line.find(']') { Some(i) => i, None => continue };
        if end_bracket < 20 { continue; }
        let ts_str = &line[1..end_bracket];
        let ts = match parse_local_ts(ts_str) {
            Some(t) => t,
            None => continue,
        };
        if line.contains("RSSI") {
            if snap.last_rssi.map(|v| ts > v).unwrap_or(true) { snap.last_rssi = Some(ts); }
        }
        let lower = line.to_lowercase();
        let is_connect = (lower.contains("rssi") && !lower.contains("disconnect"))
            || lower.contains("auto-registering controller")
            || lower.contains("byieldingregistersteamcontroller");
        if is_connect {
            if snap.last_connect.map(|v| ts > v).unwrap_or(true) { snap.last_connect = Some(ts); }
        }
        if test_controller_power_off(line) {
            if snap.last_disconnect.map(|v| ts > v).unwrap_or(true) { snap.last_disconnect = Some(ts); }
        }
    }
    snap
}

fn parse_local_ts(s: &str) -> Option<i64> {
    let parts: Vec<&str> = s.split(|c| c == '-' || c == ' ' || c == ':').collect();
    if parts.len() != 6 { return None; }
    let y: i32 = parts[0].parse().ok()?;
    let m: u32 = parts[1].parse().ok()?;
    let d: u32 = parts[2].parse().ok()?;
    let hh: u32 = parts[3].parse().ok()?;
    let mm: u32 = parts[4].parse().ok()?;
    let ss: u32 = parts[5].parse().ok()?;
    Some(naive_to_unix(y, m, d, hh, mm, ss))
}

fn naive_to_unix(y: i32, m: u32, d: u32, hh: u32, mm: u32, ss: u32) -> i64 {
    let y = y as i64 - if m <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u32;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe as i64 - 719468;
    days * 86400 + (hh as i64) * 3600 + (mm as i64) * 60 + ss as i64
}

#[derive(Debug, Clone, Default)]
pub struct ControllerDetection {
    pub connected: bool,
    pub slots: Vec<u32>,
    pub reason: String,
    pub last_rssi: Option<i64>,
    pub last_connect: Option<i64>,
    pub last_disconnect: Option<i64>,
}

#[cfg(windows)]
pub fn get_xinput_slots() -> Vec<u32> {
    use windows_sys::Win32::UI::Input::XboxController::{XInputGetState, XINPUT_STATE};
    let mut slots = Vec::new();
    for i in 0..4u32 {
        let mut state: XINPUT_STATE = unsafe { std::mem::zeroed() };
        let code = unsafe { XInputGetState(i, &mut state) };
        if code == 0 { slots.push(i); }
    }
    slots
}

#[cfg(not(windows))]
pub fn get_xinput_slots() -> Vec<u32> { vec![] }

pub fn read_controller_tail(path: &std::path::Path) -> Result<ControllerSnapshot> {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let len = f.metadata()?.len();
    let start = len.saturating_sub(131072);
    f.seek(SeekFrom::Start(start))?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf)?;
    let mut text = String::from_utf8_lossy(&buf).to_string();
    if start > 0 {
        if let Some(nl) = text.find('\n') { text = text[nl+1..].to_string(); } else { text.clear(); }
    }
    if !text.ends_with('\n') {
        if let Some(end) = text.rfind('\n') { text.truncate(end+1); } else { text.clear(); }
    }
    let mut snap = parse_controller_log(&text);
    if let Ok(meta) = std::fs::metadata(path) {
        if let Ok(m) = meta.modified() {
            if let Ok(d) = m.duration_since(std::time::UNIX_EPOCH) {
                snap.last_write = Some(d.as_secs() as i64);
            }
        }
    }
    Ok(snap)
}

pub fn detect_controller(max_age_secs: i64) -> ControllerDetection {
    let slots = get_xinput_slots();
    if !slots.is_empty() {
        return ControllerDetection { connected: true, slots, reason: "XInput connected".into(), ..Default::default() };
    }
    // Steam log fallback
    let steam_path = std::env::var_os("ProgramFiles(x86)")
        .map(|p| std::path::PathBuf::from(p).join("Steam").join("logs").join("controller.txt"));
    let candidates: Vec<std::path::PathBuf> = [
        steam_path,
        Some(std::path::PathBuf::from(r"C:\Program Files (x86)\Steam\logs\controller.txt")),
    ].into_iter().flatten().collect();
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    for p in candidates {
        if p.exists() {
            if let Ok(snap) = read_controller_tail(&p) {
                // Without steam process start time, use conservative check: require fresh connect and no disconnect after connect and recent write
                let age_ok = snap.last_connect.map(|lc| now - lc <= max_age_secs).unwrap_or(false);
                let write_ok = snap.last_write.map(|lw| now - lw <= max_age_secs).unwrap_or(false);
                let disconnect_ok = match (snap.last_connect, snap.last_disconnect) {
                    (Some(lc), Some(ld)) => lc > ld,
                    (Some(_), None) => true,
                    _ => false,
                };
                let connected = age_ok && write_ok && disconnect_ok;
                let reason = if connected { "Fresh Steam controller evidence".into() } else { "No fresh Steam controller evidence".into() };
                return ControllerDetection { connected, slots, reason, last_rssi: snap.last_rssi, last_connect: snap.last_connect, last_disconnect: snap.last_disconnect };
            }
        }
    }
    ControllerDetection { connected: false, slots, reason: "XInput disconnected; no Steam controller log evidence".into(), ..Default::default() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stale_connect_is_rejected() {
        let snap = ControllerSnapshot { last_connect: Some(1000), last_disconnect: None, last_rssi: Some(1000), last_write: Some(2000) };
        let eval = evaluate_controller_session(&snap, 500, 2000, 120);
        assert!(!eval.connected);
        assert!(eval.reason.contains("stale"));
    }

    #[test]
    fn disconnect_after_connect_rejected() {
        let snap = ControllerSnapshot { last_connect: Some(1000), last_disconnect: Some(1100), last_rssi: Some(1100), last_write: Some(1200) };
        let eval = evaluate_controller_session(&snap, 500, 1150, 120);
        assert!(!eval.connected);
    }

    #[test]
    fn fresh_connect_accepted() {
        let snap = ControllerSnapshot { last_connect: Some(1000), last_disconnect: Some(900), last_rssi: Some(1050), last_write: Some(1100) };
        let eval = evaluate_controller_session(&snap, 500, 1100, 120);
        assert!(eval.connected);
    }

    #[test]
    fn parse_log_extracts_timestamps() {
        let log = "[2026-12-01 10:00:00] Some other line\n[2026-12-01 10:01:00] RSSI good\n[2026-12-01 10:02:00] RSSI Disconnect (bad)\n";
        let snap = parse_controller_log(log);
        assert!(snap.last_rssi.is_some());
        assert!(snap.last_connect.is_some());
    }
}
