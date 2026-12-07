//! What survives a restart: the Supabase session (encrypted for this
//! Windows user with DPAPI) and the "start with Windows" Run key.

use std::path::PathBuf;
use std::ptr::{null, null_mut};

use windows_sys::Win32::Foundation::LocalFree;
use windows_sys::Win32::Security::Cryptography::*;
use windows_sys::Win32::System::Registry::*;

use crate::wide;

fn dir() -> PathBuf {
    let base = std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(|| ".".into());
    base.join("RecettasTray")
}

fn protect(data: &[u8], encrypt: bool) -> Option<Vec<u8>> {
    unsafe {
        let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: null_mut() };
        let ok = if encrypt {
            CryptProtectData(&input, null(), null(), null(), null(), CRYPTPROTECT_UI_FORBIDDEN, &mut out)
        } else {
            CryptUnprotectData(&input, null_mut(), null(), null(), null(), CRYPTPROTECT_UI_FORBIDDEN, &mut out)
        };
        if ok == 0 {
            return None;
        }
        let v = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(out.pbData as _);
        Some(v)
    }
}

pub fn save_session(json: &str) {
    let _ = std::fs::create_dir_all(dir());
    if let Some(bytes) = protect(json.as_bytes(), true) {
        let _ = std::fs::write(dir().join("session.bin"), bytes);
    }
}

pub fn load_session() -> Option<String> {
    let bytes = std::fs::read(dir().join("session.bin")).ok()?;
    String::from_utf8(protect(&bytes, false)?).ok()
}

pub fn clear_session() {
    let _ = std::fs::remove_file(dir().join("session.bin"));
}

const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
const RUN_NAME: &str = "RecettasTray";

fn run_key(write: bool) -> Option<HKEY> {
    unsafe {
        let mut key: HKEY = null_mut();
        let path = wide(RUN_KEY);
        let access = if write { KEY_SET_VALUE | KEY_QUERY_VALUE } else { KEY_QUERY_VALUE };
        (RegOpenKeyExW(HKEY_CURRENT_USER, path.as_ptr(), 0, access, &mut key) == 0).then_some(key)
    }
}

pub fn autostart() -> bool {
    let Some(key) = run_key(false) else { return false };
    unsafe {
        let name = wide(RUN_NAME);
        let found = RegQueryValueExW(key, name.as_ptr(), null(), null_mut(), null_mut(), null_mut()) == 0;
        RegCloseKey(key);
        found
    }
}

pub fn set_autostart(on: bool) {
    let Some(key) = run_key(true) else { return };
    unsafe {
        let name = wide(RUN_NAME);
        if on {
            let exe = std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default();
            let value = wide(&format!("\"{exe}\""));
            RegSetValueExW(key, name.as_ptr(), 0, REG_SZ, value.as_ptr() as *const u8, (value.len() * 2) as u32);
        } else {
            RegDeleteValueW(key, name.as_ptr());
        }
        RegCloseKey(key);
    }
}
