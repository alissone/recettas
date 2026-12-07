//! Recettas assistant in the Windows tray: click the icon (or Ctrl+Shift+
//! Space) and a small popup opens above the taskbar with the assistant
//! chat. The PC worker answers exactly as it does for the phone.
#![windows_subsystem = "windows"]

mod api;
mod net;
mod rtf;
mod store;
mod voice;

use std::cell::{Cell, RefCell};
use std::ffi::c_void;
use std::mem::{size_of, zeroed};
use std::ptr::{null, null_mut};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use windows_sys::Win32::Foundation::*;
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::ApplicationInstallationAndServicing::*;
use windows_sys::Win32::System::LibraryLoader::*;
use windows_sys::Win32::System::SystemInformation::*;
use windows_sys::Win32::System::Threading::*;
use windows_sys::Win32::System::Time::*;
use windows_sys::Win32::UI::Controls::NMHDR;
use windows_sys::Win32::UI::HiDpi::GetDpiForSystem;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::*;
use windows_sys::Win32::UI::Shell::*;
use windows_sys::Win32::UI::WindowsAndMessaging::*;

use api::{Api, Chat, Msg};

pub fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}

// --- Time ---

/// ("YYYY-MM-DD", "HH:MM") in local time, from a Postgres ISO timestamp.
pub fn local_time(iso: &str) -> Option<(String, String)> {
    let n = |a: usize, b: usize| iso.get(a..b).and_then(|s| s.parse::<u16>().ok());
    let st = SYSTEMTIME {
        wYear: n(0, 4)?,
        wMonth: n(5, 7)?,
        wDayOfWeek: 0,
        wDay: n(8, 10)?,
        wHour: n(11, 13)?,
        wMinute: n(14, 16)?,
        wSecond: n(17, 19)?,
        wMilliseconds: 0,
    };
    // Offset after the seconds (and fraction): Z, +HH:MM or -HH:MM.
    let tail = iso[19..].trim_start_matches(|c: char| c == '.' || c.is_ascii_digit());
    let offset_min: i64 = match tail.chars().next() {
        Some(sign @ ('+' | '-')) => {
            let h: i64 = tail.get(1..3)?.parse().ok()?;
            let m: i64 = tail.get(4..6).and_then(|s| s.parse().ok()).unwrap_or(0);
            if sign == '-' { -(h * 60 + m) } else { h * 60 + m }
        }
        _ => 0,
    };
    unsafe {
        let mut ft: FILETIME = zeroed();
        if SystemTimeToFileTime(&st, &mut ft) == 0 {
            return None;
        }
        let ticks = ((ft.dwHighDateTime as i64) << 32 | ft.dwLowDateTime as i64) - offset_min * 60 * 10_000_000;
        let ft = FILETIME { dwLowDateTime: ticks as u32, dwHighDateTime: (ticks >> 32) as u32 };
        let mut utc: SYSTEMTIME = zeroed();
        let mut local: SYSTEMTIME = zeroed();
        if FileTimeToSystemTime(&ft, &mut utc) == 0
            || SystemTimeToTzSpecificLocalTime(null(), &utc, &mut local) == 0
        {
            return None;
        }
        Some((
            format!("{:04}-{:02}-{:02}", local.wYear, local.wMonth, local.wDay),
            format!("{:02}:{:02}", local.wHour, local.wMinute),
        ))
    }
}

fn today() -> String {
    unsafe {
        let mut t: SYSTEMTIME = zeroed();
        GetLocalTime(&mut t);
        format!("{:04}-{:02}-{:02}", t.wYear, t.wMonth, t.wDay)
    }
}

// --- RichEdit bits (defined here to keep the windows-sys features small) ---

const EM_SETEVENTMASK: u32 = WM_USER + 69;
const EM_SETBKGNDCOLOR: u32 = WM_USER + 67;
const EM_GETTEXTRANGE: u32 = WM_USER + 75;
const EM_SETTEXTEX: u32 = WM_USER + 97;
const EM_FINDTEXTEXW: u32 = WM_USER + 124;
const EM_EXSETSEL: u32 = WM_USER + 55;
const EM_SETRECT_: u32 = 0x00B3;
const EM_SCROLLCARET_: u32 = 0x00B7;
const EM_SETCUEBANNER: u32 = 0x1501;
const ENM_LINK: isize = 0x0400_0000;
const EN_LINK: u32 = 0x070B;
const TRAY_SELECT: u32 = WM_USER;
const TRAY_KEYSELECT: u32 = WM_USER + 1;
const TRAY_BALLOON_CLICK: u32 = WM_USER + 5;
const STATIC_LEFT: u32 = 0x0;
const STATIC_CENTER: u32 = 0x1;
const STATIC_END_ELLIPSIS: u32 = 0x4000;
const ACTCTX_RESOURCE_NAME_VALID: u32 = 0x8;
const ACTCTX_ASSEMBLY_DIRECTORY_VALID: u32 = 0x4;

#[repr(C)]
#[derive(Clone, Copy)]
struct CharRange {
    min: i32,
    max: i32,
}

#[repr(C)]
struct EnLink {
    hdr: NMHDR,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    chrg: CharRange,
}

#[repr(C)]
struct TextRange {
    chrg: CharRange,
    text: *mut u16,
}

#[repr(C)]
struct FindTextEx {
    chrg: CharRange,
    text: *const u16,
    found: CharRange,
}

#[repr(C)]
struct SetTextEx {
    flags: u32,
    codepage: u32,
}

// --- Ids and messages ---

const WM_TRAY: u32 = WM_APP + 1;
const WM_EVENT: u32 = WM_APP + 2;
const WM_SHOW_POPUP: u32 = WM_APP + 3;

const ID_COMBO: i32 = 101;
const ID_NEW: i32 = 102;
const ID_BACK: i32 = 103;
const ID_RICH: i32 = 104;
const ID_INPUT: i32 = 105;
const ID_SEND: i32 = 106;
const ID_STATUS: i32 = 107;
const ID_MIC: i32 = 108;
const TIMER_REC: usize = 2;
const ID_TITLE: i32 = 110;
const ID_EMAIL: i32 = 111;
const ID_PASS: i32 = 112;
const ID_LOGIN: i32 = 113;
const ID_LOGIN_MSG: i32 = 114;

const IDM_OPEN: usize = 201;
const IDM_AUTOSTART: usize = 202;
const IDM_LOGOUT: usize = 203;
const IDM_EXIT: usize = 204;

const CLASS: &str = "RecettasTrayPopup";
const HOTKEY_ID: i32 = 1;

const CREAM: u32 = 0x00F3F8FF; // COLORREF is 0x00BBGGRR: #FFF8F3
const ORANGE: u32 = 0x00428CFF; // #FF8C42
const BROWN: u32 = 0x00134589; // #8B4513

// --- Background work ---

enum Event {
    LoggedIn,
    LoginFailed(String),
    NeedLogin,
    Chats(Vec<Chat>, Option<String>),
    Messages(String, Vec<Msg>),
    Waiting,
    Replied(String, String),
    Note(String, String, usize),
    Error(String),
    Transcribed(Result<String, String>),
}

#[derive(Clone)]
struct Worker {
    hwnd: usize,
    tx: Sender<Event>,
    api: Arc<Mutex<Api>>,
}

impl Worker {
    fn emit(&self, ev: Event) {
        let _ = self.tx.send(ev);
        unsafe { PostMessageW(self.hwnd as HWND, WM_EVENT, 0, 0) };
    }

    fn fail(&self, e: String) {
        if e == "SESSION_EXPIRED" {
            self.emit(Event::NeedLogin);
        } else {
            self.emit(Event::Error(e));
        }
    }

    fn api<T>(&self, f: impl FnOnce(&mut Api) -> Result<T, String>) -> Result<T, String> {
        let mut api = self.api.lock().unwrap_or_else(|p| p.into_inner());
        f(&mut api)
    }

    fn spawn(&self, job: impl FnOnce(&Worker) -> Result<(), String> + Send + 'static) {
        let w = self.clone();
        std::thread::spawn(move || {
            if let Err(e) = job(&w) {
                w.fail(e);
            }
        });
    }

    fn load_chats(&self, select: Option<String>) {
        self.spawn(move |w| {
            let chats = w.api(|a| a.chats())?;
            w.emit(Event::Chats(chats, select));
            Ok(())
        });
    }

    fn load_messages(&self, chat: String) {
        self.spawn(move |w| {
            let msgs = w.api(|a| a.messages(&chat))?;
            w.emit(Event::Messages(chat, msgs));
            Ok(())
        });
    }

    fn new_chat(&self) {
        self.spawn(|w| {
            let chat = w.api(|a| a.create_chat())?;
            let chats = w.api(|a| a.chats())?;
            w.emit(Event::Chats(chats, Some(chat.id)));
            Ok(())
        });
    }

    /// Sends, then follows the message until the worker answers it.
    fn send(&self, chat: Option<String>, text: String) {
        self.spawn(move |w| {
            let chat = match chat {
                Some(c) => c,
                None => {
                    let c = w.api(|a| a.create_chat())?;
                    let chats = w.api(|a| a.chats())?;
                    w.emit(Event::Chats(chats, Some(c.id.clone())));
                    c.id
                }
            };
            let id = w.api(|a| a.send(&chat, &text))?;
            w.emit(Event::Messages(chat.clone(), w.api(|a| a.messages(&chat))?));
            let start = Instant::now();
            let mut last = String::new();
            while start.elapsed() < Duration::from_secs(15 * 60) {
                std::thread::sleep(Duration::from_millis(1200));
                let (status, _) = match w.api(|a| a.status(&id)) {
                    Ok(s) => s,
                    Err(e) if e == "SESSION_EXPIRED" => return Err(e),
                    Err(_) => continue, // a network blip: keep waiting
                };
                if status != last && (status == "processing" || status == "requested") {
                    w.emit(Event::Waiting);
                    let msgs = w.api(|a| a.messages(&chat))?;
                    w.emit(Event::Messages(chat.clone(), msgs));
                }
                if status == "done" || status == "error" {
                    let msgs = w.api(|a| a.messages(&chat))?;
                    let reply = msgs
                        .iter()
                        .rev()
                        .find(|m| m.role == "assistant")
                        .map(|m| m.content.clone())
                        .unwrap_or_default();
                    w.emit(Event::Messages(chat.clone(), msgs));
                    w.emit(Event::Replied(chat, if status == "done" { reply } else { String::new() }));
                    return Ok(());
                }
                last = status;
            }
            w.emit(Event::Replied(chat, String::new()));
            Ok(())
        });
    }

    fn note(&self, id: String, section: usize) {
        self.spawn(move |w| {
            let (title, body) = w.api(|a| a.note(&id))?;
            w.emit(Event::Note(title, body, section));
            Ok(())
        });
    }

    fn login(&self, email: String, password: String) {
        self.spawn(move |w| {
            match w.api(|a| a.login(&email, &password)) {
                Ok(()) => w.emit(Event::LoggedIn),
                Err(e) => w.emit(Event::LoginFailed(e)),
            }
            Ok(())
        });
    }
}

// --- UI state ---

#[derive(Clone, Copy)]
struct Ui {
    hwnd: HWND,
    combo: HWND,
    new_btn: HWND,
    back: HWND,
    rich: HWND,
    input: HWND,
    send: HWND,
    mic: HWND,
    status: HWND,
    title: HWND,
    email: HWND,
    pass: HWND,
    login: HWND,
    login_msg: HWND,
    font: HFONT,
    font_big: HFONT,
    bg: HBRUSH,
    small_icon: HICON,
    dpi: i32,
}

#[derive(PartialEq, Clone, Copy)]
enum View {
    Login,
    Chat,
    Note,
}

struct State {
    view: View,
    chats: Vec<Chat>,
    current: Option<String>,
    msgs: Vec<Msg>,
    links: Vec<(String, String)>,
    waiting: usize,
    hidden_at: Instant,
}

thread_local! {
    static UI: Cell<Option<Ui>> = const { Cell::new(None) };
    static STATE: RefCell<State> = RefCell::new(State {
        view: View::Login,
        chats: Vec::new(),
        current: None,
        msgs: Vec::new(),
        links: Vec::new(),
        waiting: 0,
        hidden_at: Instant::now() - Duration::from_secs(5),
    });
    static WORKER: RefCell<Option<Worker>> = const { RefCell::new(None) };
    static EVENTS: RefCell<Option<Receiver<Event>>> = const { RefCell::new(None) };
    static TASKBAR_CREATED: Cell<u32> = const { Cell::new(0) };
}

fn ui() -> Ui {
    UI.with(|u| u.get()).expect("ui")
}

fn worker() -> Worker {
    WORKER.with(|w| w.borrow().clone()).expect("worker")
}

fn state<T>(f: impl FnOnce(&mut State) -> T) -> T {
    STATE.with(|s| f(&mut s.borrow_mut()))
}

fn px(v: i32) -> i32 {
    v * ui().dpi / 96
}

fn set_text(h: HWND, s: &str) {
    let w = wide(s);
    unsafe { SetWindowTextW(h, w.as_ptr()) };
}

fn get_text(h: HWND) -> String {
    unsafe {
        let n = GetWindowTextLengthW(h);
        let mut buf = vec![0u16; n as usize + 1];
        let got = GetWindowTextW(h, buf.as_mut_ptr(), buf.len() as i32);
        String::from_utf16_lossy(&buf[..got as usize])
    }
}

fn show(h: HWND, on: bool) {
    unsafe { ShowWindow(h, if on { SW_SHOW } else { SW_HIDE }) };
}

// --- Icon, drawn in code (no resource compiler needed) ---

fn make_icon(size: i32) -> HICON {
    unsafe {
        let mut bmi: BITMAPINFO = zeroed();
        bmi.bmiHeader.biSize = size_of::<BITMAPINFOHEADER>() as u32;
        bmi.bmiHeader.biWidth = size;
        bmi.bmiHeader.biHeight = -size;
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;
        let mut bits: *mut c_void = null_mut();
        let color = CreateDIBSection(null_mut(), &bmi, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        let px = std::slice::from_raw_parts_mut(bits as *mut u32, (size * size) as usize);
        let s = size as f32;
        let c = s / 2.0;
        let r = s / 2.0 - 0.5;
        let dot_r = s * 0.075;
        let dots = [c - s * 0.21, c, c + s * 0.21];
        for y in 0..size {
            for x in 0..size {
                let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
                let d = ((fx - c).powi(2) + (fy - c).powi(2)).sqrt();
                let a = (r - d + 0.5).clamp(0.0, 1.0);
                let mut w = 0.0f32;
                for dx in dots {
                    let dd = ((fx - dx).powi(2) + (fy - c).powi(2)).sqrt();
                    w = w.max((dot_r - dd + 0.5).clamp(0.0, 1.0));
                }
                let (or, og, ob) = (255.0, 140.0, 66.0);
                let rr = or + (255.0 - or) * w;
                let gg = og + (255.0 - og) * w;
                let bb = ob + (255.0 - ob) * w;
                let (pr, pg, pb, pa) = ((rr * a) as u32, (gg * a) as u32, (bb * a) as u32, (255.0 * a) as u32);
                px[(y * size + x) as usize] = pa << 24 | pr << 16 | pg << 8 | pb;
            }
        }
        let mask = CreateBitmap(size, size, 1, 1, null());
        let info = ICONINFO { fIcon: TRUE, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color };
        let icon = CreateIconIndirect(&info);
        DeleteObject(mask);
        DeleteObject(color);
        icon
    }
}

// --- Tray ---

fn tray_data(hwnd: HWND, icon: HICON) -> NOTIFYICONDATAW {
    let mut nid: NOTIFYICONDATAW = unsafe { zeroed() };
    nid.cbSize = size_of::<NOTIFYICONDATAW>() as u32;
    nid.hWnd = hwnd;
    nid.uID = 1;
    nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
    nid.uCallbackMessage = WM_TRAY;
    nid.hIcon = icon;
    for (i, ch) in "Assistente Recettas (Ctrl+Shift+Espaço)".encode_utf16().take(127).enumerate() {
        nid.szTip[i] = ch;
    }
    nid
}

fn add_tray() {
    let u = ui();
    let mut nid = tray_data(u.hwnd, u.small_icon);
    unsafe {
        Shell_NotifyIconW(NIM_ADD, &nid);
        nid.Anonymous.uVersion = NOTIFYICON_VERSION_4;
        Shell_NotifyIconW(NIM_SETVERSION, &nid);
    }
}

fn notify(title: &str, text: &str) {
    let u = ui();
    let mut nid = tray_data(u.hwnd, u.small_icon);
    nid.uFlags = NIF_INFO;
    for (i, ch) in title.encode_utf16().take(63).enumerate() {
        nid.szInfoTitle[i] = ch;
    }
    let short: String = text.replace(['*', '#', '`', '='], "").chars().take(200).collect();
    for (i, ch) in short.encode_utf16().take(255).enumerate() {
        nid.szInfo[i] = ch;
    }
    nid.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON;
    nid.hBalloonIcon = u.small_icon;
    unsafe { Shell_NotifyIconW(NIM_MODIFY, &nid) };
}

fn tray_menu() {
    let u = ui();
    let logged = state(|s| s.view != View::Login);
    unsafe {
        let menu = CreatePopupMenu();
        let item = |id: usize, text: &str, flags: u32| {
            let w = wide(text);
            AppendMenuW(menu, MF_STRING | flags, id, w.as_ptr());
        };
        item(IDM_OPEN, "Abrir\tCtrl+Shift+Espaço", 0);
        item(IDM_AUTOSTART, "Iniciar com o Windows", if store::autostart() { MF_CHECKED } else { 0 });
        if logged {
            item(IDM_LOGOUT, "Sair da conta", 0);
        }
        AppendMenuW(menu, MF_SEPARATOR, 0, null());
        item(IDM_EXIT, "Fechar", 0);
        let mut pt: POINT = zeroed();
        GetCursorPos(&mut pt);
        SetForegroundWindow(u.hwnd);
        TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, pt.x, pt.y, 0, u.hwnd, null());
        PostMessageW(u.hwnd, WM_NULL, 0, 0);
        DestroyMenu(menu);
    }
}

// --- Popup ---

const W: i32 = 430;
const H: i32 = 620;

fn popup_visible() -> bool {
    unsafe { IsWindowVisible(ui().hwnd) != 0 }
}

fn show_popup() {
    let u = ui();
    unsafe {
        let mut work: RECT = zeroed();
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &mut work as *mut RECT as *mut c_void, 0);
        let (w, h) = (px(W), px(H).min(work.bottom - work.top - px(24)));
        let x = work.right - w - px(12);
        let y = work.bottom - h - px(12);
        SetWindowPos(u.hwnd, HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW);
        SetForegroundWindow(u.hwnd);
    }
    let (view, current) = state(|s| (s.view, s.current.clone()));
    unsafe {
        SetFocus(if view == View::Login { u.email } else { u.input });
    }
    if view == View::Chat {
        match current {
            Some(c) => worker().load_messages(c),
            None => worker().load_chats(None),
        }
    }
}

fn hide_popup() {
    unsafe { ShowWindow(ui().hwnd, SW_HIDE) };
    state(|s| s.hidden_at = Instant::now());
}

fn toggle_popup() {
    if popup_visible() {
        hide_popup();
    } else if state(|s| s.hidden_at.elapsed() > Duration::from_millis(400)) {
        // (A click on the tray icon first deactivates, and so hides, the
        // popup: that same click must not open it again.)
        show_popup();
    }
}

fn layout() {
    let u = ui();
    let view = state(|s| s.view);
    let mut rc: RECT = unsafe { zeroed() };
    unsafe { GetClientRect(u.hwnd, &mut rc) };
    let (w, h) = (rc.right, rc.bottom);
    let m = px(12);
    let row = px(30);
    unsafe {
        let mv = |hh: HWND, x: i32, y: i32, cw: i32, ch: i32| {
            MoveWindow(hh, x, y, cw, ch, 1);
        };
        // Login
        mv(u.title, m, px(80), w - 2 * m, px(34));
        mv(u.email, m * 2, px(150), w - 4 * m, row);
        mv(u.pass, m * 2, px(190), w - 4 * m, row);
        mv(u.login, m * 2, px(236), w - 4 * m, px(34));
        mv(u.login_msg, m * 2, px(282), w - 4 * m, px(60));
        // Chat / note
        let top = m + px(4);
        mv(u.back, m, top, px(120), row);
        mv(u.combo, m, top, w - 2 * m - px(40), px(300));
        mv(u.new_btn, w - m - px(34), top, px(34), row);
        let input_h = px(64);
        let status_h = px(20);
        let rich_top = top + row + px(8);
        let rich_bottom = h - m - input_h - status_h - px(6);
        mv(u.rich, m, rich_top, w - 2 * m, rich_bottom - rich_top);
        mv(u.status, m, rich_bottom + px(2), w - 2 * m, status_h);
        mv(u.input, m, h - m - input_h, w - 2 * m - px(78), input_h);
        let half = (input_h - px(4)) / 2;
        mv(u.send, w - m - px(70), h - m - input_h, px(70), half);
        mv(u.mic, w - m - px(70), h - m - half, px(70), half);
        let inset = RECT { left: px(6), top: px(4), right: w - 2 * m - px(6), bottom: rich_bottom - rich_top - px(4) };
        SendMessageW(u.rich, EM_SETRECT_, 0, &inset as *const RECT as LPARAM);
    }
    let login = view == View::Login;
    for h in [u.title, u.email, u.pass, u.login, u.login_msg] {
        show(h, login);
    }
    for h in [u.rich, u.input, u.send, u.mic, u.status] {
        show(h, !login);
    }
    show(u.combo, view == View::Chat);
    show(u.new_btn, view == View::Chat);
    show(u.back, view == View::Note);
}

fn set_view(v: View) {
    state(|s| s.view = v);
    layout();
    unsafe { InvalidateRect(ui().hwnd, null(), 1) };
}

fn set_rtf(doc: rtf::Doc) {
    let u = ui();
    state(|s| s.links = doc.links);
    let mut bytes = doc.rtf.into_bytes();
    bytes.push(0);
    let st = SetTextEx { flags: 0, codepage: 0 };
    unsafe {
        SendMessageW(u.rich, WM_SETREDRAW, 0, 0);
        SendMessageW(u.rich, EM_SETTEXTEX, &st as *const SetTextEx as WPARAM, bytes.as_ptr() as LPARAM);
        SendMessageW(u.rich, WM_SETREDRAW, 1, 0);
        InvalidateRect(u.rich, null(), 1);
    }
}

fn render_conversation() {
    let msgs = state(|s| s.msgs.clone());
    set_rtf(rtf::conversation(&msgs, &today()));
    unsafe { SendMessageW(ui().rich, WM_VSCROLL, SB_BOTTOM as WPARAM, 0) };
}

fn set_status(text: &str) {
    set_text(ui().status, text);
}

fn fill_combo() {
    let u = ui();
    let (chats, current) = state(|s| (s.chats.clone(), s.current.clone()));
    let today = today();
    unsafe {
        SendMessageW(u.combo, CB_RESETCONTENT, 0, 0);
        for c in &chats {
            let when = rtf::stamp(&c.last_at, &today);
            let label = if when.is_empty() { c.title.clone() } else { format!("{}   ·   {}", c.title, when) };
            let w = wide(&label);
            SendMessageW(u.combo, CB_ADDSTRING, 0, w.as_ptr() as LPARAM);
        }
        let idx = chats.iter().position(|c| Some(&c.id) == current.as_ref()).map(|i| i as isize).unwrap_or(-1);
        SendMessageW(u.combo, CB_SETCURSEL, idx as WPARAM, 0);
    }
}

fn send_current() {
    let u = ui();
    let text = get_text(u.input).trim().to_string();
    if text.is_empty() {
        return;
    }
    set_text(u.input, "");
    if state(|s| s.view) == View::Note {
        set_view(View::Chat);
        render_conversation();
    }
    let chat = state(|s| {
        s.waiting += 1;
        s.current.clone()
    });
    set_status("Enviando…");
    worker().send(chat, text);
}

fn do_login() {
    let u = ui();
    let email = get_text(u.email).trim().to_string();
    let pass = get_text(u.pass);
    if email.is_empty() || pass.is_empty() {
        set_text(u.login_msg, "Preencha e-mail e senha.");
        return;
    }
    set_text(u.login_msg, "Entrando…");
    unsafe { EnableWindow(u.login, 0) };
    worker().login(email, pass);
}

fn open_link(href: &str) {
    if let Some(rest) = href.strip_prefix("note:") {
        let (id, frag) = rest.split_once('#').unwrap_or((rest, ""));
        let section = frag.strip_prefix('s').and_then(|n| n.parse().ok()).unwrap_or(0);
        set_status("Abrindo nota…");
        worker().note(id.to_string(), section);
        return;
    }
    let url = if href.starts_with("www.") { format!("https://{href}") } else { href.to_string() };
    if !(url.starts_with("https://") || url.starts_with("http://") || url.starts_with("mailto:")) {
        return;
    }
    let (op, target) = (wide("open"), wide(&url));
    unsafe { ShellExecuteW(null_mut(), op.as_ptr(), target.as_ptr(), null(), null(), SW_SHOWNORMAL) };
}

fn on_link(link: &EnLink) {
    if link.msg != WM_LBUTTONUP {
        return;
    }
    let u = ui();
    let len = (link.chrg.max - link.chrg.min).max(0) as usize;
    let mut buf = vec![0u16; len + 1];
    let mut tr = TextRange { chrg: link.chrg, text: buf.as_mut_ptr() };
    unsafe { SendMessageW(u.rich, EM_GETTEXTRANGE, 0, &mut tr as *mut TextRange as LPARAM) };
    let text = String::from_utf16_lossy(&buf[..len]);
    // Some RichEdit versions include the field instruction in the range.
    if let Some(i) = text.find("HYPERLINK \"") {
        let rest = &text[i + 11..];
        if let Some(end) = rest.find('"') {
            return open_link(&rest[..end]);
        }
    }
    let label = text.trim().to_string();
    let href = state(|s| s.links.iter().find(|(l, _)| l.trim() == label).map(|(_, h)| h.clone()));
    if let Some(h) = href {
        open_link(&h);
    }
}

fn scroll_to(heading: &str) {
    let u = ui();
    let w = wide(heading);
    let mut ft = FindTextEx { chrg: CharRange { min: 0, max: -1 }, text: w.as_ptr(), found: CharRange { min: -1, max: -1 } };
    unsafe {
        let pos = SendMessageW(u.rich, EM_FINDTEXTEXW, 1 /* FR_DOWN */, &mut ft as *mut FindTextEx as LPARAM);
        if pos >= 0 {
            // From the bottom, so the caret ends up near the top.
            SendMessageW(u.rich, WM_VSCROLL, SB_BOTTOM as WPARAM, 0);
            let sel = ft.found;
            SendMessageW(u.rich, EM_EXSETSEL, 0, &sel as *const CharRange as LPARAM);
            SendMessageW(u.rich, EM_SCROLLCARET_, 0, 0);
            SetFocus(u.rich);
        }
    }
}

fn handle_event(ev: Event) {
    let u = ui();
    match ev {
        Event::LoggedIn => {
            unsafe { EnableWindow(u.login, 1) };
            set_text(u.pass, "");
            set_text(u.login_msg, "");
            set_view(View::Chat);
            set_status("Carregando conversas…");
            worker().load_chats(None);
            unsafe { SetFocus(u.input) };
        }
        Event::LoginFailed(e) => {
            unsafe { EnableWindow(u.login, 1) };
            set_text(u.login_msg, &e);
        }
        Event::NeedLogin => {
            state(|s| {
                s.chats.clear();
                s.current = None;
                s.msgs.clear();
            });
            set_text(u.login_msg, "Sua sessão expirou. Entre de novo.");
            set_view(View::Login);
        }
        Event::Chats(chats, select) => {
            let pick = state(|s| {
                s.chats = chats;
                let keep = select.or_else(|| s.current.clone()).filter(|id| s.chats.iter().any(|c| &c.id == id));
                s.current = keep.or_else(|| s.chats.first().map(|c| c.id.clone()));
                s.current.clone()
            });
            fill_combo();
            set_status("");
            match pick {
                Some(c) => worker().load_messages(c),
                None => {
                    state(|s| s.msgs.clear());
                    render_conversation();
                }
            }
        }
        Event::Messages(chat, msgs) => {
            let mine = state(|s| {
                if s.current.as_deref() == Some(chat.as_str()) {
                    s.msgs = msgs;
                    true
                } else {
                    false
                }
            });
            if mine && state(|s| s.view) == View::Chat {
                render_conversation();
            }
            if state(|s| s.waiting) == 0 {
                set_status("");
            }
        }
        Event::Waiting => set_status("O assistente está pensando…"),
        Event::Replied(chat, text) => {
            let left = state(|s| {
                s.waiting = s.waiting.saturating_sub(1);
                s.waiting
            });
            set_status(if left > 0 { "O assistente está pensando…" } else { "" });
            if !popup_visible() && !text.is_empty() {
                notify("Assistente", &text);
            }
            // The chat's preview/order changed.
            let _ = chat;
            worker().load_chats(None);
        }
        Event::Note(title, body, section) => {
            set_view(View::Note);
            set_rtf(rtf::note(&title, &body));
            set_status("Para editar, abra a nota no app.");
            match rtf::section_heading(&body, section) {
                Some(h) => scroll_to(&h),
                None => unsafe {
                    SendMessageW(u.rich, WM_VSCROLL, SB_TOP as WPARAM, 0);
                },
            }
        }
        Event::Error(e) => {
            state(|s| s.waiting = 0);
            set_status(&format!("\u{26A0} {e}"));
        }
        Event::Transcribed(result) => {
            unsafe { EnableWindow(u.mic, 1) };
            match result {
                Ok(text) => {
                    let old = get_text(u.input);
                    let joined = if old.trim().is_empty() {
                        text
                    } else {
                        format!("{} {text}", old.trim_end())
                    };
                    set_text(u.input, &joined);
                    unsafe {
                        SetFocus(u.input);
                        let end = joined.encode_utf16().count();
                        SendMessageW(u.input, 0x00B1 /* EM_SETSEL */, end, end as LPARAM);
                    }
                    set_status("Confira o texto e tecle Enter para enviar.");
                }
                Err(e) => set_status(&format!("\u{26A0} {e}")),
            }
        }
    }
}

// --- Voice input (voice.rs) ---

thread_local! {
    static RECORDING: RefCell<Option<(voice::Recording, Instant)>> = const { RefCell::new(None) };
}

/// The mic button / F2: start recording, or stop and transcribe.
fn toggle_mic() {
    let u = ui();
    let current = RECORDING.with(|r| r.borrow_mut().take());
    if let Some((rec, _)) = current {
        unsafe {
            KillTimer(u.hwnd, TIMER_REC);
            EnableWindow(u.mic, 0);
        }
        set_text(u.mic, "\u{1F3A4} Falar");
        set_status("Transcrevendo…");
        let w = worker();
        std::thread::spawn(move || {
            let result = rec.finish().and_then(|samples| voice::transcribe(&samples));
            w.emit(Event::Transcribed(result));
        });
        return;
    }
    match voice::start() {
        Ok(rec) => {
            RECORDING.with(|r| *r.borrow_mut() = Some((rec, Instant::now())));
            set_text(u.mic, "\u{25A0} Parar");
            unsafe { SetTimer(u.hwnd, TIMER_REC, 200, None) };
            recording_tick();
        }
        Err(e) => set_status(&format!("\u{26A0} {e}")),
    }
}

/// "● Gravando 0:04 ▮▮▮▯▯" while recording; stops at the time limit.
fn recording_tick() {
    let info = RECORDING.with(|r| {
        r.borrow().as_ref().map(|(rec, at)| {
            (at.elapsed().as_secs() as u32, rec.level.load(std::sync::atomic::Ordering::Relaxed))
        })
    });
    let Some((secs, level)) = info else { return };
    if secs >= voice::MAX_SECONDS {
        toggle_mic();
        return;
    }
    let bars = (((level as f32 / 32767.0).sqrt() * 8.0).round() as usize).min(8);
    let meter = "\u{25AE}".repeat(bars) + &"\u{25AF}".repeat(8 - bars);
    set_status(&format!(
        "\u{25CF} Gravando {}:{:02}   {meter}   (F2 ou \u{25A0} para parar)",
        secs / 60,
        secs % 60
    ));
}

// --- Window procedure ---

fn loword(v: usize) -> u32 {
    (v & 0xFFFF) as u32
}

fn hiword(v: usize) -> u32 {
    ((v >> 16) & 0xFFFF) as u32
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if msg != 0 && msg == TASKBAR_CREATED.with(|t| t.get()) {
        add_tray();
        return 0;
    }
    match msg {
        WM_TRAY => {
            match loword(lparam as usize) {
                // NOTIFYICON_VERSION_4 sends WM_LBUTTONUP *and* NIN_SELECT for
                // one left click (and WM_RBUTTONUP *and* WM_CONTEXTMENU for a
                // right click): react to one of each, or a click opens and
                // closes the popup in the same go.
                TRAY_SELECT | TRAY_KEYSELECT | TRAY_BALLOON_CLICK => toggle_popup(),
                WM_CONTEXTMENU => tray_menu(),
                _ => {}
            }
            0
        }
        WM_SHOW_POPUP => {
            show_popup();
            0
        }
        WM_HOTKEY => {
            toggle_popup();
            0
        }
        WM_TIMER => {
            if wparam == TIMER_REC {
                recording_tick();
            }
            0
        }
        WM_EVENT => {
            loop {
                let ev = EVENTS.with(|e| e.borrow().as_ref().and_then(|rx| rx.try_recv().ok()));
                match ev {
                    Some(ev) => handle_event(ev),
                    None => break,
                }
            }
            0
        }
        WM_ACTIVATE => {
            if loword(wparam) == WA_INACTIVE && popup_visible() {
                hide_popup();
            }
            0
        }
        WM_SIZE => {
            if UI.with(|u| u.get()).is_some() {
                layout();
            }
            0
        }
        WM_COMMAND => {
            let id = loword(wparam) as i32;
            let code = hiword(wparam);
            if lparam == 0 {
                // Tray menu.
                match id as usize {
                    IDM_OPEN => show_popup(),
                    IDM_AUTOSTART => store::set_autostart(!store::autostart()),
                    IDM_LOGOUT => {
                        worker().api(|a| {
                            a.logout();
                            Ok(())
                        }).ok();
                        handle_event(Event::NeedLogin);
                        set_text(ui().login_msg, "");
                    }
                    IDM_EXIT => {
                        DestroyWindow(hwnd);
                    }
                    _ => {}
                }
                return 0;
            }
            match (id, code) {
                (ID_SEND, _) => send_current(),
                (ID_MIC, _) => toggle_mic(),
                (ID_LOGIN, _) => do_login(),
                (ID_NEW, _) => {
                    set_status("Nova conversa…");
                    worker().new_chat();
                }
                (ID_BACK, _) => {
                    set_view(View::Chat);
                    render_conversation();
                    set_status("");
                }
                (ID_COMBO, CBN_SELCHANGE) => {
                    let idx = SendMessageW(ui().combo, CB_GETCURSEL, 0, 0);
                    let chat = state(|s| {
                        let c = s.chats.get(idx as usize).map(|c| c.id.clone());
                        if c.is_some() {
                            s.current = c.clone();
                            s.msgs.clear();
                        }
                        c
                    });
                    if let Some(c) = chat {
                        render_conversation();
                        worker().load_messages(c);
                    }
                }
                _ => {}
            }
            0
        }
        WM_NOTIFY => {
            let hdr = &*(lparam as *const NMHDR);
            if hdr.code == EN_LINK {
                on_link(&*(lparam as *const EnLink));
            }
            0
        }
        WM_CTLCOLORSTATIC => {
            let u = ui();
            let hdc = wparam as HDC;
            SetBkColor(hdc, CREAM);
            let from = lparam as HWND;
            SetTextColor(hdc, if from == u.login_msg || from == u.status { BROWN } else { 0x00141B2D });
            u.bg as LRESULT
        }
        WM_PAINT => {
            let mut ps: PAINTSTRUCT = zeroed();
            let hdc = BeginPaint(hwnd, &mut ps);
            let mut rc: RECT = zeroed();
            GetClientRect(hwnd, &mut rc);
            rc.bottom = px(3);
            let brush = CreateSolidBrush(ORANGE);
            FillRect(hdc, &rc, brush);
            DeleteObject(brush);
            EndPaint(hwnd, &ps);
            0
        }
        WM_DESTROY => {
            let u = ui();
            let nid = tray_data(u.hwnd, u.small_icon);
            Shell_NotifyIconW(NIM_DELETE, &nid);
            UnregisterHotKey(hwnd, HOTKEY_ID);
            PostQuitMessage(0);
            0
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// `--demo`: a sample conversation, no network (to check the rendering).
fn demo() {
    let m = |role: &str, content: &str, status: &str, at: &str| Msg {
        role: role.into(),
        content: content.into(),
        status: status.into(),
        error: String::new(),
        created_at: at.into(),
        audio: false,
    };
    let msgs = vec![
        m("user", "qual a senha do wifi e onde fica o roteador?", "done", "2026-12-07T21:10:00+00:00"),
        m("assistant", "A rede é **Casa5G** e a senha é `batata123` [Wi-fi de casa › Rede](note:e718c90f-de8e-45dd-add4-d29a292e852e#s1).\n\nO roteador fica:\n- na **sala**, atrás da TV\n- [ ] trocar o cabo [Alta]{.hi}\n\n::: tip Dica\nSe cair, reinicie o roteador.\n:::\n\n```stats\n[{\"label\": \"Gasto do mês\", \"value\": \"R$ 1.234\", \"hint\": \"+8%\"}]\n```", "", "2026-12-07T21:10:09+00:00"),
        m("user", "e o que tenho pra fazer hoje?", "processing", "2026-12-07T21:11:00+00:00"),
    ];
    state(|s| {
        s.chats = vec![Chat { id: "demo".into(), title: "Assistente".into(), last_at: "2026-12-07T21:11:00+00:00".into() }];
        s.current = Some("demo".into());
        s.msgs = msgs;
    });
    set_view(View::Chat);
    fill_combo();
    render_conversation();
    set_status("O assistente está pensando…");
    show_popup_quiet();
}

/// Shows the popup without asking the server for anything.
fn show_popup_quiet() {
    let u = ui();
    unsafe {
        let mut work: RECT = zeroed();
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &mut work as *mut RECT as *mut c_void, 0);
        let (w, h) = (px(W), px(H).min(work.bottom - work.top - px(24)));
        SetWindowPos(u.hwnd, HWND_TOPMOST, work.right - w - px(12), work.bottom - h - px(12), w, h, SWP_SHOWWINDOW);
        SetForegroundWindow(u.hwnd);
    }
}

// --- Setup ---

/// Common-controls v6 look without an embedded manifest: borrow the one
/// shell32.dll carries (resource 124).
fn enable_visual_styles() {
    unsafe {
        let mut dir = [0u16; 260];
        let n = GetSystemDirectoryW(dir.as_mut_ptr(), 260) as usize;
        let mut dir = dir[..n].to_vec();
        dir.push(0);
        let src = wide("shell32.dll");
        let mut ctx: ACTCTXW = zeroed();
        ctx.cbSize = size_of::<ACTCTXW>() as u32;
        ctx.dwFlags = ACTCTX_RESOURCE_NAME_VALID | ACTCTX_ASSEMBLY_DIRECTORY_VALID;
        ctx.lpSource = src.as_ptr();
        ctx.lpAssemblyDirectory = dir.as_ptr();
        ctx.lpResourceName = 124 as *const u16;
        let h = CreateActCtxW(&ctx);
        if h != INVALID_HANDLE_VALUE {
            let mut cookie = 0usize;
            ActivateActCtx(h, &mut cookie);
        }
    }
}

fn font(size_pt: i32, bold: bool, dpi: i32) -> HFONT {
    let face = wide("Segoe UI");
    unsafe {
        CreateFontW(
            -(size_pt * dpi / 72),
            0,
            0,
            0,
            if bold { 600 } else { 400 },
            0,
            0,
            0,
            DEFAULT_CHARSET as u32,
            OUT_DEFAULT_PRECIS as u32,
            CLIP_DEFAULT_PRECIS as u32,
            CLEARTYPE_QUALITY as u32,
            DEFAULT_PITCH as u32,
            face.as_ptr(),
        )
    }
}

unsafe fn child(parent: HWND, class: &str, text: &str, style: u32, ex: u32, id: i32) -> HWND {
    let c = wide(class);
    let t = wide(text);
    CreateWindowExW(
        ex,
        c.as_ptr(),
        t.as_ptr(),
        WS_CHILD | WS_VISIBLE | style,
        0,
        0,
        10,
        10,
        parent,
        id as usize as HMENU,
        GetModuleHandleW(null()),
        null(),
    )
}

fn main() {
    unsafe {
        // One instance: a second launch just opens the first one's popup.
        let mutex_name = wide("RecettasTraySingleInstance");
        CreateMutexW(null(), 1, mutex_name.as_ptr());
        if GetLastError() == ERROR_ALREADY_EXISTS {
            let class = wide(CLASS);
            let other = FindWindowW(class.as_ptr(), null());
            if !other.is_null() {
                PostMessageW(other, WM_SHOW_POPUP, 0, 0);
            }
            return;
        }

        SetProcessDPIAware();
        enable_visual_styles();
        let rich_lib = wide("Msftedit.dll");
        LoadLibraryW(rich_lib.as_ptr());

        let hinst = GetModuleHandleW(null());
        let dpi = GetDpiForSystem() as i32;
        let small = GetSystemMetrics(SM_CXSMICON);
        let small_icon = make_icon(small);
        let big_icon = make_icon(GetSystemMetrics(SM_CXICON));
        let bg = CreateSolidBrush(CREAM);
        let class = wide(CLASS);
        let wc = WNDCLASSEXW {
            cbSize: size_of::<WNDCLASSEXW>() as u32,
            style: CS_DROPSHADOW,
            lpfnWndProc: Some(wndproc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: hinst,
            hIcon: big_icon,
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            hbrBackground: bg,
            lpszMenuName: null(),
            lpszClassName: class.as_ptr(),
            hIconSm: small_icon,
        };
        RegisterClassExW(&wc);
        let title = wide("Assistente Recettas");
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
            class.as_ptr(),
            title.as_ptr(),
            WS_POPUP | WS_BORDER,
            0,
            0,
            W * dpi / 96,
            H * dpi / 96,
            null_mut(),
            null_mut(),
            hinst,
            null(),
        );

        let ui = Ui {
            hwnd,
            combo: child(hwnd, "COMBOBOX", "", CBS_DROPDOWNLIST as u32 | WS_VSCROLL | WS_TABSTOP, 0, ID_COMBO),
            new_btn: child(hwnd, "BUTTON", "+", BS_PUSHBUTTON as u32 | WS_TABSTOP, 0, ID_NEW),
            back: child(hwnd, "BUTTON", "\u{2190} Conversa", BS_PUSHBUTTON as u32, 0, ID_BACK),
            rich: child(
                hwnd,
                "RICHEDIT50W",
                "",
                WS_VSCROLL | ES_MULTILINE as u32 | ES_READONLY as u32 | ES_AUTOVSCROLL as u32,
                0,
                ID_RICH,
            ),
            input: child(
                hwnd,
                "EDIT",
                "",
                ES_MULTILINE as u32 | ES_AUTOVSCROLL as u32 | WS_VSCROLL | WS_TABSTOP,
                WS_EX_CLIENTEDGE,
                ID_INPUT,
            ),
            send: child(hwnd, "BUTTON", "Enviar", BS_DEFPUSHBUTTON as u32 | WS_TABSTOP, 0, ID_SEND),
            mic: child(hwnd, "BUTTON", "\u{1F3A4} Falar", BS_PUSHBUTTON as u32 | WS_TABSTOP, 0, ID_MIC),
            status: child(hwnd, "STATIC", "", STATIC_LEFT | STATIC_END_ELLIPSIS, 0, ID_STATUS),
            title: child(hwnd, "STATIC", "Assistente Recettas", STATIC_CENTER, 0, ID_TITLE),
            email: child(hwnd, "EDIT", "", ES_AUTOHSCROLL as u32 | WS_TABSTOP, WS_EX_CLIENTEDGE, ID_EMAIL),
            pass: child(
                hwnd,
                "EDIT",
                "",
                ES_AUTOHSCROLL as u32 | ES_PASSWORD as u32 | WS_TABSTOP,
                WS_EX_CLIENTEDGE,
                ID_PASS,
            ),
            login: child(hwnd, "BUTTON", "Entrar", BS_DEFPUSHBUTTON as u32 | WS_TABSTOP, 0, ID_LOGIN),
            login_msg: child(hwnd, "STATIC", "Use a mesma conta do app.", STATIC_CENTER, 0, ID_LOGIN_MSG),
            font: font(10, false, dpi),
            font_big: font(16, true, dpi),
            bg,
            small_icon,
            dpi,
        };
        UI.with(|u| u.set(Some(ui)));
        for h in [ui.combo, ui.new_btn, ui.back, ui.input, ui.send, ui.mic, ui.status, ui.email, ui.pass, ui.login, ui.login_msg] {
            SendMessageW(h, WM_SETFONT, ui.font as WPARAM, 1);
        }
        SendMessageW(ui.title, WM_SETFONT, ui.font_big as WPARAM, 1);
        SendMessageW(ui.rich, EM_SETEVENTMASK, 0, ENM_LINK);
        SendMessageW(ui.rich, EM_SETBKGNDCOLOR, 0, CREAM as LPARAM);
        for (h, cue) in [(ui.email, "E-mail"), (ui.pass, "Senha")] {
            let w = wide(cue);
            SendMessageW(h, EM_SETCUEBANNER, 1, w.as_ptr() as LPARAM);
        }

        let (tx, rx) = channel();
        let mut api = Api::default();
        let logged = api.restore();
        WORKER.with(|w| {
            *w.borrow_mut() = Some(Worker { hwnd: hwnd as usize, tx, api: Arc::new(Mutex::new(api)) })
        });
        EVENTS.with(|e| *e.borrow_mut() = Some(rx));

        let tc = wide("TaskbarCreated");
        TASKBAR_CREATED.with(|t| t.set(RegisterWindowMessageW(tc.as_ptr())));
        add_tray();
        RegisterHotKey(hwnd, HOTKEY_ID, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, VK_SPACE as u32);

        if std::env::args().any(|a| a == "--demo") {
            demo();
        } else if logged {
            set_view(View::Chat);
            worker().load_chats(None);
        } else {
            set_view(View::Login);
            show_popup();
        }

        let mut msg: MSG = zeroed();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            if msg.message == WM_KEYDOWN {
                let shift = GetKeyState(VK_SHIFT as i32) < 0;
                let key = msg.wParam as u16;
                if key == VK_RETURN && msg.hwnd == ui.input && !shift {
                    send_current();
                    continue;
                }
                if key == VK_RETURN && (msg.hwnd == ui.email || msg.hwnd == ui.pass) {
                    do_login();
                    continue;
                }
                if key == VK_TAB && msg.hwnd == ui.email {
                    SetFocus(ui.pass);
                    continue;
                }
                if key == VK_F2 && state(|s| s.view) == View::Chat {
                    toggle_mic();
                    continue;
                }
                if key == VK_ESCAPE {
                    hide_popup();
                    continue;
                }
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}
