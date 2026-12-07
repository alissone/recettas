//! HTTPS through WinHTTP, which ships with Windows: no TLS crate to build.

use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::OnceLock;

use windows_sys::Win32::Networking::WinHttp::*;

use crate::wide;

struct Handle(*mut c_void);
// The session handle is thread-safe per WinHTTP's docs.
unsafe impl Send for Handle {}
unsafe impl Sync for Handle {}

impl Drop for Handle {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { WinHttpCloseHandle(self.0) };
        }
    }
}

fn session() -> Result<*mut c_void, String> {
    static SESSION: OnceLock<Handle> = OnceLock::new();
    let h = SESSION.get_or_init(|| unsafe {
        let agent = wide("RecettasTray/0.1");
        let h = WinHttpOpen(agent.as_ptr(), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null(), null(), 0);
        if !h.is_null() {
            WinHttpSetTimeouts(h, 10_000, 10_000, 20_000, 30_000);
        }
        Handle(h)
    });
    if h.0.is_null() {
        Err(format!("WinHttpOpen falhou ({})", last_error()))
    } else {
        Ok(h.0)
    }
}

fn last_error() -> u32 {
    unsafe { windows_sys::Win32::Foundation::GetLastError() }
}

fn fail(what: &str) -> String {
    let code = last_error();
    match code {
        12002 => "Sem resposta do servidor (tempo esgotado)".into(),
        12007 | 12029 => "Sem conexão com a internet".into(),
        _ => format!("{what} falhou (erro {code})"),
    }
}

/// One request; returns (HTTP status, body). `url` must be https.
pub fn request(
    method: &str,
    url: &str,
    headers: &[(&str, String)],
    body: Option<&str>,
) -> Result<(u32, String), String> {
    let rest = url.strip_prefix("https://").ok_or("só https")?;
    let (host, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    unsafe {
        let session = session()?;
        let host_w = wide(host);
        let connect = Handle(WinHttpConnect(session, host_w.as_ptr(), 443, 0));
        if connect.0.is_null() {
            return Err(fail("Conexão"));
        }
        let method_w = wide(method);
        let path_w = wide(path);
        let req = Handle(WinHttpOpenRequest(
            connect.0,
            method_w.as_ptr(),
            path_w.as_ptr(),
            null(),
            null(),
            null(),
            WINHTTP_FLAG_SECURE,
        ));
        if req.0.is_null() {
            return Err(fail("Requisição"));
        }
        let mut head = String::new();
        for (k, v) in headers {
            head.push_str(k);
            head.push_str(": ");
            head.push_str(v);
            head.push_str("\r\n");
        }
        let head_w: Vec<u16> = head.encode_utf16().collect();
        let body = body.unwrap_or("").as_bytes();
        let ok = WinHttpSendRequest(
            req.0,
            if head_w.is_empty() { null() } else { head_w.as_ptr() },
            head_w.len() as u32,
            if body.is_empty() { null() } else { body.as_ptr() as *const c_void },
            body.len() as u32,
            body.len() as u32,
            0,
        );
        if ok == 0 || WinHttpReceiveResponse(req.0, null_mut()) == 0 {
            return Err(fail("Envio"));
        }
        let mut status: u32 = 0;
        let mut size = 4u32;
        WinHttpQueryHeaders(
            req.0,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            null(),
            &mut status as *mut u32 as *mut c_void,
            &mut size,
            null_mut(),
        );
        let mut out = Vec::new();
        loop {
            let mut avail = 0u32;
            if WinHttpQueryDataAvailable(req.0, &mut avail) == 0 {
                return Err(fail("Leitura"));
            }
            if avail == 0 {
                break;
            }
            let start = out.len();
            out.resize(start + avail as usize, 0);
            let mut read = 0u32;
            if WinHttpReadData(req.0, out[start..].as_mut_ptr() as *mut c_void, avail, &mut read) == 0 {
                return Err(fail("Leitura"));
            }
            out.truncate(start + read as usize);
        }
        Ok((status, String::from_utf8_lossy(&out).into_owned()))
    }
}
