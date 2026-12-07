//! The Supabase calls the phone's BotChatRepository makes, over REST.
//! Flow (migration 047): insert a role='user' message with status
//! 'requested'; the PC worker answers it and marks it 'done'.

use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use crate::{net, store};

pub const URL: &str = "https://jixjuabvprbyupmaqtma.supabase.co";
// The public anon key (same one the app ships); access is limited by RLS.
pub const KEY: &str = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImppeGp1YWJ2cHJieXVwbWFxdG1hIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODE2NTE1MDgsImV4cCI6MjA5NzIyNzUwOH0.RSCK1BMUSA_6M3THDOVnJQzP9RpcPspCL75R7UcBnbk";

#[derive(Clone)]
pub struct Chat {
    pub id: String,
    pub title: String,
    pub last_at: String,
}

#[derive(Clone)]
pub struct Msg {
    pub role: String,
    pub content: String,
    pub status: String,
    pub error: String,
    pub created_at: String,
    pub audio: bool,
}

struct Session {
    access: String,
    refresh: String,
    expires_at: u64,
    user_id: String,
}

#[derive(Default)]
pub struct Api {
    session: Option<Session>,
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

fn s(v: &Value, k: &str) -> String {
    v.get(k).and_then(Value::as_str).unwrap_or("").to_string()
}

fn error_text(status: u32, body: &str) -> String {
    let v: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let msg = ["error_description", "msg", "message", "error"]
        .iter()
        .map(|k| s(&v, k))
        .find(|m| !m.is_empty())
        .unwrap_or_else(|| body.chars().take(160).collect());
    match msg.as_str() {
        "Invalid login credentials" => "E-mail ou senha incorretos".into(),
        _ => format!("{msg} (HTTP {status})"),
    }
}

impl Api {
    /// Restores the saved session, if any.
    pub fn restore(&mut self) -> bool {
        if let Some(text) = store::load_session() {
            if let Ok(v) = serde_json::from_str::<Value>(&text) {
                self.session = Some(Session {
                    access: s(&v, "access"),
                    refresh: s(&v, "refresh"),
                    expires_at: v["expires_at"].as_u64().unwrap_or(0),
                    user_id: s(&v, "user_id"),
                });
            }
        }
        self.session.is_some()
    }

    fn take_auth(&mut self, body: &str) -> Result<(), String> {
        let v: Value = serde_json::from_str(body).map_err(|e| e.to_string())?;
        let session = Session {
            access: s(&v, "access_token"),
            refresh: s(&v, "refresh_token"),
            expires_at: now() + v["expires_in"].as_u64().unwrap_or(3600),
            user_id: s(&v["user"], "id"),
        };
        if session.access.is_empty() || session.user_id.is_empty() {
            return Err("Resposta de login inesperada".into());
        }
        store::save_session(
            &json!({"access": session.access, "refresh": session.refresh,
                    "expires_at": session.expires_at, "user_id": session.user_id})
            .to_string(),
        );
        self.session = Some(session);
        Ok(())
    }

    fn auth(&mut self, grant: &str, body: Value) -> Result<(), String> {
        let (status, text) = net::request(
            "POST",
            &format!("{URL}/auth/v1/token?grant_type={grant}"),
            &[("apikey", KEY.into()), ("Content-Type", "application/json".into())],
            Some(&body.to_string()),
        )?;
        if status != 200 {
            return Err(error_text(status, &text));
        }
        self.take_auth(&text)
    }

    pub fn login(&mut self, email: &str, password: &str) -> Result<(), String> {
        self.auth("password", json!({"email": email, "password": password}))
    }

    pub fn logout(&mut self) {
        self.session = None;
        store::clear_session();
    }

    fn refresh(&mut self) -> Result<(), String> {
        let token = self.session.as_ref().map(|s| s.refresh.clone()).ok_or("Sem sessão")?;
        match self.auth("refresh_token", json!({"refresh_token": token})) {
            Err(e) if e.contains("HTTP 400") || e.contains("HTTP 401") => {
                self.logout();
                Err("SESSION_EXPIRED".into())
            }
            r => r,
        }
    }

    /// A PostgREST call with the user's token, refreshed when needed.
    fn rest(&mut self, method: &str, path: &str, body: Option<Value>) -> Result<Value, String> {
        if self.session.as_ref().is_some_and(|s| s.expires_at < now() + 60) {
            self.refresh()?;
        }
        for attempt in 0..2 {
            let token = self.session.as_ref().map(|s| s.access.clone()).ok_or("SESSION_EXPIRED")?;
            let body_text = body.as_ref().map(Value::to_string);
            let (status, text) = net::request(
                method,
                &format!("{URL}/rest/v1/{path}"),
                &[
                    ("apikey", KEY.into()),
                    ("Authorization", format!("Bearer {token}")),
                    ("Content-Type", "application/json".into()),
                    ("Prefer", "return=representation".into()),
                ],
                body_text.as_deref(),
            )?;
            if status == 401 && attempt == 0 {
                self.refresh()?;
                continue;
            }
            if !(200..300).contains(&status) {
                return Err(error_text(status, &text));
            }
            return Ok(serde_json::from_str(&text).unwrap_or(Value::Null));
        }
        Err("SESSION_EXPIRED".into())
    }

    fn user_id(&self) -> String {
        self.session.as_ref().map(|s| s.user_id.clone()).unwrap_or_default()
    }

    pub fn chats(&mut self) -> Result<Vec<Chat>, String> {
        let v = self.rest(
            "GET",
            "bot_chats?select=id,title,last_message_at,created_at\
             &order=last_message_at.desc.nullslast,created_at.desc&limit=40",
            None,
        )?;
        Ok(v.as_array()
            .into_iter()
            .flatten()
            .map(|c| Chat {
                id: s(c, "id"),
                title: s(c, "title"),
                last_at: {
                    let t = s(c, "last_message_at");
                    if t.is_empty() { s(c, "created_at") } else { t }
                },
            })
            .collect())
    }

    pub fn messages(&mut self, chat_id: &str) -> Result<Vec<Msg>, String> {
        let v = self.rest(
            "GET",
            &format!(
                "bot_messages?chat_id=eq.{chat_id}&select=*&order=created_at.desc&limit=60"
            ),
            None,
        )?;
        let mut out: Vec<Msg> = v
            .as_array()
            .into_iter()
            .flatten()
            .map(|m| Msg {
                role: s(m, "role"),
                content: s(m, "content"),
                status: s(m, "status"),
                error: s(m, "error_message"),
                created_at: s(m, "created_at"),
                audio: !s(m, "audio_path").is_empty(),
            })
            .collect();
        out.reverse();
        Ok(out)
    }

    pub fn create_chat(&mut self) -> Result<Chat, String> {
        let v = self.rest(
            "POST",
            "bot_chats",
            Some(json!({"user_id": self.user_id(), "title": "Assistente"})),
        )?;
        let c = &v[0];
        Ok(Chat { id: s(c, "id"), title: s(c, "title"), last_at: s(c, "created_at") })
    }

    /// Queues a question; returns the message id.
    pub fn send(&mut self, chat_id: &str, text: &str) -> Result<String, String> {
        let v = self.rest(
            "POST",
            "bot_messages",
            Some(json!({"chat_id": chat_id, "user_id": self.user_id(), "role": "user",
                        "content": text, "status": "requested"})),
        )?;
        Ok(s(&v[0], "id"))
    }

    /// (status, error_message) of a sent message.
    pub fn status(&mut self, msg_id: &str) -> Result<(String, String), String> {
        let v = self.rest(
            "GET",
            &format!("bot_messages?id=eq.{msg_id}&select=status,error_message"),
            None,
        )?;
        Ok((s(&v[0], "status"), s(&v[0], "error_message")))
    }

    pub fn note(&mut self, id: &str) -> Result<(String, String), String> {
        let v = self.rest("GET", &format!("notes?id=eq.{id}&select=title,body"), None)?;
        if v.as_array().is_none_or(|a| a.is_empty()) {
            return Err("Essa nota não existe mais.".into());
        }
        Ok((s(&v[0], "title"), s(&v[0], "body")))
    }
}
