# Recettas tray (Windows)

The assistant chat in the Windows notification area: click the icon (or
**Ctrl+Shift+Space**) and a small popup opens above the taskbar. It talks to
Supabase exactly like the phone (`bot_chats` / `bot_messages`, migration 047),
so the PC worker answers it the same way.

- One ~400 KB exe, ~15 MB of RAM. Raw Win32 (`windows-sys`), WinHTTP for HTTPS
  (part of Windows), the RichEdit control for formatted replies. No browser
  engine, no GUI framework, no installer.
- Replies are Markdown rendered as RTF: bold, lists, checkboxes, tables,
  `:::` callouts, `==highlight==`, pills. Charts and stats blocks become text.
- Note citations (`note:<id>#sN`) open the note inside the popup at the cited
  section; editing is in the app. Other links open in the browser.
- Login is the app's account; the session is saved encrypted for this Windows
  user (DPAPI) in `%APPDATA%\RecettasTray\session.bin`.
- Right-click the icon: start with Windows, sign out, close. A reply that
  arrives while the popup is closed shows a Windows notification.

## Build

Needs only Rust. The GNU toolchain works without Visual Studio:

```
cd rust/recettas-tray
cargo build --release        # target/release/recettas-tray.exe
cargo test --release         # Markdown -> RTF and note sections
target\release\recettas-tray.exe --demo   # sample chat, no network
```

Flutter ignores this folder; `target/` is git-ignored.
