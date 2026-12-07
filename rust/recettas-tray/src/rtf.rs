//! Markdown (the assistant's replies and the quick-note format) to RTF for
//! the RichEdit control: headings, bold/italic/code, lists, checkboxes,
//! quotes, simple tables, ::: callouts, ==highlight==, [pills]{.hi}, and
//! links as clickable fields. ```chart / ```stats blocks become text.

use serde_json::Value;

use crate::api::Msg;

// Colour table indexes (see HEADER).
const ORANGE: u8 = 3;
const GRAY: u8 = 4;
const RED: u8 = 5;
const GREEN: u8 = 6;
const AMBER: u8 = 7;
const BLUE: u8 = 8;
const PURPLE: u8 = 9;
const TEAL: u8 = 11;
const PINK: u8 = 12;

const HEADER: &str = concat!(
    r"{\rtf1\ansi\ansicpg1252\deff0",
    r"{\fonttbl{\f0\fswiss Segoe UI;}{\f1\fmodern Consolas;}{\f2\fnil Segoe UI Symbol;}}",
    r"{\colortbl ;\red45\green27\blue20;\red139\green69\blue19;\red230\green120\blue40;",
    r"\red140\green130\blue125;\red192\green57\blue43;\red46\green125\blue79;\red183\green121\blue31;",
    r"\red47\green109\blue181;\red123\green79\blue166;\red255\green233\blue138;\red42\green140\blue140;",
    r"\red194\green69\blue122;}",
    r"\viewkind4\uc1\f0\fs20\cf1 ",
);

pub struct Doc {
    pub rtf: String,
    /// (label, href) of every link, to resolve clicks.
    pub links: Vec<(String, String)>,
}

#[derive(Default)]
struct Out {
    rtf: String,
    links: Vec<(String, String)>,
}

fn esc(s: &str, out: &mut String) {
    for c in s.chars() {
        match c {
            '\\' => out.push_str(r"\\"),
            '{' => out.push_str(r"\{"),
            '}' => out.push_str(r"\}"),
            '\t' => out.push_str(r"\tab "),
            c if (c as u32) < 128 => out.push(c),
            c => {
                let mut buf = [0u16; 2];
                for unit in c.encode_utf16(&mut buf) {
                    out.push_str(&format!(r"\u{}?", *unit as i16));
                }
            }
        }
    }
}

fn find(chars: &[char], from: usize, pat: &str) -> Option<usize> {
    let p: Vec<char> = pat.chars().collect();
    (from..chars.len().saturating_sub(p.len() - 1)).find(|&i| chars[i..].starts_with(&p))
}

fn starts(chars: &[char], i: usize, pat: &str) -> bool {
    let p: Vec<char> = pat.chars().collect();
    chars[i..].starts_with(&p)
}

fn pill_colour(classes: &str) -> Option<u8> {
    classes.split(|c: char| c == '.' || c.is_whitespace()).find_map(|c| match c {
        "hi" => Some(RED),
        "med" | "warn" => Some(AMBER),
        "lo" | "good" => Some(GREEN),
        "mvp" | "pill" => Some(ORANGE),
        "info" => Some(BLUE),
        "late" => Some(GRAY),
        _ => None,
    })
}

impl Out {
    fn text(&mut self, s: &str) {
        esc(s, &mut self.rtf);
    }

    fn link(&mut self, label: &str, href: &str) {
        let label = if label.trim().is_empty() { href } else { label };
        self.rtf.push_str(r#"{\field{\*\fldinst{HYPERLINK ""#);
        esc(href, &mut self.rtf);
        self.rtf.push_str(r#""}}{\fldrslt{\ul\cf3 "#);
        let mut inner = Out::default();
        if label.starts_with("http://") || label.starts_with("https://") {
            // A bare URL: parsing it again would find the same link forever.
            inner.text(label);
        } else {
            inner.inline(label);
        }
        self.rtf.push_str(&inner.rtf);
        self.rtf.push_str("}}}");
        self.links.push((label.replace(['*', '`'], ""), href.to_string()));
    }

    fn inline(&mut self, line: &str) {
        let c: Vec<char> = line.chars().collect();
        let mut i = 0;
        let mut plain = String::new();
        macro_rules! flush {
            () => {
                if !plain.is_empty() {
                    let p = std::mem::take(&mut plain);
                    self.text(&p);
                }
            };
        }
        while i < c.len() {
            let rest_str = || c[i..].iter().collect::<String>();
            if starts(&c, i, "**") {
                if let Some(end) = find(&c, i + 2, "**") {
                    flush!();
                    self.rtf.push_str(r"{\b ");
                    self.inline(&c[i + 2..end].iter().collect::<String>());
                    self.rtf.push('}');
                    i = end + 2;
                    continue;
                }
            }
            if starts(&c, i, "==") {
                if let Some(end) = find(&c, i + 2, "==") {
                    flush!();
                    self.rtf.push_str(r"{\highlight10 ");
                    self.inline(&c[i + 2..end].iter().collect::<String>());
                    self.rtf.push('}');
                    i = end + 2;
                    continue;
                }
            }
            if c[i] == '`' {
                if let Some(end) = find(&c, i + 1, "`") {
                    flush!();
                    self.rtf.push_str(r"{\f1\fs18\cf2 ");
                    self.text(&c[i + 1..end].iter().collect::<String>());
                    self.rtf.push('}');
                    i = end + 1;
                    continue;
                }
            }
            if starts(&c, i, "[[") {
                if let Some(end) = find(&c, i + 2, "]]") {
                    flush!();
                    let inner: String = c[i + 2..end].iter().collect();
                    let label = inner.split('|').next_back().unwrap_or("").trim().to_string();
                    self.rtf.push_str(r"{\b\cf3 ");
                    self.text(&label);
                    self.rtf.push('}');
                    i = end + 2;
                    continue;
                }
            }
            if c[i] == '[' {
                if let Some(close) = find(&c, i + 1, "]") {
                    let label: String = c[i + 1..close].iter().collect();
                    if starts(&c, close, "](") {
                        if let Some(end) = find(&c, close + 2, ")") {
                            flush!();
                            let href: String = c[close + 2..end].iter().collect();
                            let href = href.trim().trim_matches(['<', '>']).to_string();
                            self.link(&label, &href);
                            i = end + 1;
                            continue;
                        }
                    }
                    if starts(&c, close, "]{") {
                        if let Some(end) = find(&c, close + 2, "}") {
                            flush!();
                            let classes: String = c[close + 2..end].iter().collect();
                            if classes.contains("mono") {
                                self.rtf.push_str(r"{\f1\fs18 ");
                                self.text(&label);
                            } else if let Some(col) = pill_colour(&classes) {
                                self.rtf.push_str(&format!(r"{{\b\cf{col} "));
                                self.text(&format!("\u{2009}{}\u{2009}", label.replace(['*', '`'], "")));
                            } else {
                                self.rtf.push('{');
                                self.text(&label);
                            }
                            self.rtf.push('}');
                            i = end + 1;
                            continue;
                        }
                    }
                }
            }
            if (c[i] == '*' || c[i] == '_')
                && c.get(i + 1).is_some_and(|n| !n.is_whitespace() && *n != c[i])
                && (i == 0 || !c[i - 1].is_alphanumeric())
            {
                let mark = c[i].to_string();
                if let Some(end) = find(&c, i + 1, &mark) {
                    if !c[end - 1].is_whitespace() {
                        flush!();
                        self.rtf.push_str(r"{\i ");
                        self.inline(&c[i + 1..end].iter().collect::<String>());
                        self.rtf.push('}');
                        i = end + 1;
                        continue;
                    }
                }
            }
            if c[i] == 'h' && (starts(&c, i, "https://") || starts(&c, i, "http://")) {
                let r = rest_str();
                let url: String = r
                    .chars()
                    .take_while(|ch| !ch.is_whitespace() && !matches!(ch, ')' | ']' | '>' | '"'))
                    .collect();
                let url = url.trim_end_matches(['.', ',', ';', ':', '!', '?']).to_string();
                flush!();
                let n = url.chars().count();
                self.link(&url, &url);
                i += n;
                continue;
            }
            plain.push(c[i]);
            i += 1;
        }
        flush!();
    }

    fn par(&mut self) {
        self.rtf.push_str("\\par\n");
    }

    /// Block-level Markdown. `bar` prefixes every line (callout bodies).
    fn markdown(&mut self, text: &str, align: &str) {
        let lines: Vec<&str> = text.split('\n').collect();
        let mut i = 0;
        let mut bars: Vec<u8> = Vec::new(); // open ::: callouts, by colour
        let mut fences: Vec<usize> = Vec::new(); // their colon counts
        while i < lines.len() {
            let raw = lines[i].trim_end_matches('\r');
            let line = raw.trim_start();
            let indent = raw.len() - line.len();
            let lead = |o: &mut Out, bars: &[u8], extra: &str| {
                o.rtf.push_str(r"\pard");
                o.rtf.push_str(align);
                o.rtf.push_str(extra);
                o.rtf.push(' ');
                for col in bars {
                    o.rtf.push_str(&format!(r"{{\cf{col}\f2 \u9475?}}  "));
                }
            };

            // Code fences (```chart / ```stats summarised).
            if line.starts_with("```") || line.starts_with("~~~") {
                let fence: String = line.chars().take_while(|ch| *ch == '`' || *ch == '~').collect();
                let lang = line[fence.len()..].trim().to_string();
                let mut body = Vec::new();
                i += 1;
                while i < lines.len() && !lines[i].trim().starts_with(fence.as_str()) {
                    body.push(lines[i].trim_end_matches('\r'));
                    i += 1;
                }
                i += 1;
                let body = body.join("\n");
                if lang == "stats" || lang == "chart" {
                    self.special(&lang, &body, align);
                    continue;
                }
                for l in body.split('\n') {
                    lead(self, &bars, r"\sb0\sa0");
                    self.rtf.push_str(r"{\f1\fs18\cf2 ");
                    self.text(if l.is_empty() { " " } else { l });
                    self.rtf.push('}');
                    self.par();
                }
                continue;
            }

            // ::: callouts (nesting: outer fence has more colons).
            if line.starts_with(":::") {
                let colons = line.chars().take_while(|ch| *ch == ':').count();
                let rest = line[colons..].trim();
                if rest.is_empty() {
                    if fences.last() == Some(&colons) {
                        fences.pop();
                        bars.pop();
                    }
                    i += 1;
                    continue;
                }
                let (name, title) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
                let col = match name.to_ascii_lowercase().as_str() {
                    "tip" | "success" | "green" => GREEN,
                    "warn" | "warning" | "caution" | "amber" | "yellow" => AMBER,
                    "critical" | "danger" | "red" => RED,
                    "blue" | "info" => BLUE,
                    "purple" => PURPLE,
                    "teal" => TEAL,
                    "pink" => PINK,
                    "gray" | "grey" | "panel" | "split" | "plain" | "prose" | "lead" | "questions" => GRAY,
                    _ => ORANGE,
                };
                let shown = if title.is_empty() && !matches!(name, "panel" | "split" | "lead" | "plain" | "prose" | "questions") {
                    name.to_string()
                } else {
                    title.to_string()
                };
                fences.push(colons);
                bars.push(col);
                if !shown.is_empty() && name != "split" {
                    lead(self, &bars, r"\sb60");
                    self.rtf.push_str(&format!(r"{{\b\fs17\cf{col} "));
                    self.text(&shown.to_uppercase());
                    self.rtf.push('}');
                    self.par();
                }
                i += 1;
                continue;
            }

            if line.is_empty() {
                if bars.is_empty() {
                    self.rtf.push_str(r"\pard\sb0\sa0\fs10 ");
                    self.par();
                    self.rtf.push_str(r"\fs20 ");
                }
                i += 1;
                continue;
            }

            // Headings.
            if let Some(level) = line.find(|ch| ch != '#').filter(|&n| (1..=6).contains(&n) && line[n..].starts_with(' ')) {
                let size = match level { 1 => 30, 2 => 26, 3 => 23, _ => 21 };
                lead(self, &bars, r"\sb120\sa40");
                self.rtf.push_str(&format!(r"{{\b\fs{size} "));
                self.inline(line[level..].trim());
                self.rtf.push('}');
                self.par();
                i += 1;
                continue;
            }

            // Rules.
            if line.chars().all(|ch| ch == '-' || ch == '*' || ch == '_') && line.len() >= 3 {
                lead(self, &bars, "");
                self.rtf.push_str(r"{\cf4 ");
                self.text(&"\u{2500}".repeat(24));
                self.rtf.push('}');
                self.par();
                i += 1;
                continue;
            }

            // Tables: cells separated by a dot; the separator row dropped.
            if line.starts_with('|') {
                let cells: Vec<&str> = line.trim_matches('|').split('|').map(str::trim).collect();
                if cells.iter().all(|c| c.chars().all(|ch| matches!(ch, '-' | ':' | ' '))) {
                    i += 1;
                    continue;
                }
                let header = lines.get(i + 1).is_some_and(|n| n.trim().starts_with("|-") || n.trim().starts_with("| -") || n.trim().starts_with("|:"));
                lead(self, &bars, r"\sa20");
                if header {
                    self.rtf.push_str(r"{\b ");
                }
                for (k, cell) in cells.iter().enumerate() {
                    if k > 0 {
                        self.rtf.push_str(r"{\cf4   \u183?  }");
                    }
                    self.inline(cell);
                }
                if header {
                    self.rtf.push('}');
                }
                self.par();
                i += 1;
                continue;
            }

            // Quotes.
            if let Some(q) = line.strip_prefix('>') {
                lead(self, &bars, r"\li200");
                self.rtf.push_str(r"{\i\cf2 ");
                self.inline(q.trim());
                self.rtf.push('}');
                self.par();
                i += 1;
                continue;
            }

            // Lists and checkboxes.
            let depth = (indent / 2).min(4) as i32;
            let bullet = if let Some(r) = line.strip_prefix("- [ ] ").or_else(|| line.strip_prefix("* [ ] ")) {
                Some(("\u{2610}".to_string(), r))
            } else if let Some(r) = line.strip_prefix("- [x] ").or_else(|| line.strip_prefix("- [X] ")) {
                Some(("\u{2611}".to_string(), r))
            } else if let Some(r) = line.strip_prefix("- ").or_else(|| line.strip_prefix("* ")).or_else(|| line.strip_prefix("+ ")) {
                Some(("\u{2022}".to_string(), r))
            } else {
                let n: String = line.chars().take_while(char::is_ascii_digit).collect();
                if !n.is_empty() && line[n.len()..].starts_with(". ") {
                    Some((format!("{n}."), &line[n.len() + 2..]))
                } else {
                    None
                }
            };
            if let Some((mark, rest)) = bullet {
                let li = 300 + depth * 280;
                lead(self, &bars, &format!(r"\li{li}\fi-220\sa20"));
                self.rtf.push_str(r"{\cf3 ");
                self.text(&mark);
                self.rtf.push_str(r"}\tab ");
                self.inline(rest);
                self.par();
                i += 1;
                continue;
            }

            lead(self, &bars, r"\sa40");
            self.inline(line);
            self.par();
            i += 1;
        }
    }

    fn special(&mut self, kind: &str, body: &str, align: &str) {
        let v: Value = serde_json::from_str(body).unwrap_or(Value::Null);
        let start = |o: &mut Out| {
            o.rtf.push_str(r"\pard");
            o.rtf.push_str(align);
            o.rtf.push_str(r"\sa20 ");
        };
        if kind == "stats" {
            for item in v.as_array().into_iter().flatten() {
                start(self);
                let g = |k: &str| item.get(k).map(|x| x.as_str().map(String::from).unwrap_or(x.to_string())).unwrap_or_default();
                self.rtf.push_str(r"{\cf2 ");
                self.text(&g("label"));
                self.rtf.push_str(r": }{\b\fs24 ");
                self.text(&g("value"));
                self.rtf.push('}');
                let hint = g("hint");
                if !hint.is_empty() && hint != "null" {
                    self.rtf.push_str(r"{\cf4\fs17   ");
                    self.text(&hint);
                    self.rtf.push('}');
                }
                self.par();
            }
            return;
        }
        // Chart: the title and the numbers, one row per label.
        start(self);
        self.rtf.push_str(r"{\b\cf3 ");
        self.text(&format!("\u{25A0} {}", v["title"].as_str().unwrap_or("Gráfico")));
        self.rtf.push('}');
        self.par();
        let labels: Vec<String> = v["labels"].as_array().into_iter().flatten()
            .map(|l| l.as_str().map(String::from).unwrap_or(l.to_string())).collect();
        let series: Vec<&Value> = v["series"].as_array().into_iter().flatten().collect();
        for (k, label) in labels.iter().enumerate().take(24) {
            start(self);
            self.text(label);
            self.text(": ");
            let vals: Vec<String> = series.iter()
                .filter_map(|s| s["data"].get(k))
                .map(|x| x.to_string())
                .collect();
            self.rtf.push_str(r"{\b ");
            self.text(&vals.join(" / "));
            self.rtf.push('}');
            self.par();
        }
    }

    fn finish(mut self) -> Doc {
        self.rtf.insert_str(0, HEADER);
        self.rtf.push('}');
        Doc { rtf: self.rtf, links: self.links }
    }
}

/// "14:32" (today) or "07/12 14:32", in local time, from an ISO timestamp.
pub fn stamp(iso: &str, today: &str) -> String {
    let local = crate::local_time(iso);
    match local {
        Some((date, time)) if date == today => time,
        Some((date, time)) => format!("{}/{} {}", &date[8..10], &date[5..7], time),
        None => String::new(),
    }
}

pub fn conversation(msgs: &[Msg], today: &str) -> Doc {
    let mut o = Out::default();
    if msgs.is_empty() {
        o.rtf.push_str(r"\pard\qc\sb600{\cf4 ");
        o.text("Pergunte qualquer coisa ao assistente.\nEle consulta suas notas com estrela, afazeres, reuniões…");
        o.rtf.push('}');
        o.par();
    }
    for m in msgs {
        let when = stamp(&m.created_at, today);
        if m.role == "user" {
            o.rtf.push_str(r"\pard\qr\sb160\sa20{\fs16\cf4 ");
            o.text(&format!("Você · {when}"));
            o.rtf.push('}');
            o.par();
            let text = if m.content.trim().is_empty() && m.audio { "\u{1F3A4} Mensagem de voz" } else { m.content.trim() };
            o.rtf.push_str(r"\pard\qr\sa20{\cf2 ");
            for (k, l) in text.split('\n').enumerate() {
                if k > 0 {
                    o.rtf.push_str(r"\line ");
                }
                o.text(l);
            }
            o.rtf.push('}');
            o.par();
            match m.status.as_str() {
                "requested" | "processing" => {
                    o.rtf.push_str(r"\pard\qr{\i\fs17\cf4 ");
                    o.text(if m.status == "requested" { "na fila…" } else { "pensando…" });
                    o.rtf.push('}');
                    o.par();
                }
                "error" => {
                    o.rtf.push_str(r"\pard\qr{\fs17\cf5 ");
                    o.text(&format!("\u{26A0} {}", if m.error.is_empty() { "erro" } else { &m.error }));
                    o.rtf.push('}');
                    o.par();
                }
                _ => {}
            }
        } else {
            o.rtf.push_str(r"\pard\ql\sb160\sa20{\fs16\cf3\b ");
            o.text("Assistente");
            o.rtf.push_str(r"}{\fs16\cf4 ");
            o.text(&format!(" · {when}"));
            o.rtf.push('}');
            o.par();
            o.markdown(&m.content, r"\ql");
        }
    }
    o.finish()
}

pub fn note(title: &str, body: &str) -> Doc {
    let mut o = Out::default();
    let mut text = body.replace("\r\n", "\n");
    // Front matter: dropped (only the title matters here).
    if text.starts_with("---\n") {
        if let Some(end) = text[4..].find("\n---") {
            let after = 4 + end + 4;
            text = text[after.min(text.len())..].trim_start_matches(['\n', ' ']).to_string();
        }
    }
    o.rtf.push_str(r"\pard\sa120{\b\fs32 ");
    o.text(if title.trim().is_empty() { "Sem título" } else { title.trim() });
    o.rtf.push('}');
    o.par();
    o.markdown(&text, r"\ql");
    o.finish()
}

/// Heading text of section `n` of a note: same split as the app and the
/// worker (top-level headings, outside code fences and ::: blocks).
pub fn section_heading(body: &str, n: usize) -> Option<String> {
    if n == 0 {
        return None;
    }
    let mut fence: Option<String> = None;
    let mut colons: Vec<usize> = Vec::new();
    let mut count = 0;
    for raw in body.replace("\r\n", "\n").split('\n') {
        let t = raw.trim();
        if let Some(f) = &fence {
            if t.starts_with(f.as_str()) && t.chars().all(|c| c == f.chars().next().unwrap()) {
                fence = None;
            }
            continue;
        }
        if raw.trim_start().starts_with("```") || raw.trim_start().starts_with("~~~") {
            fence = Some(raw.trim_start().chars().take_while(|c| *c == '`' || *c == '~').collect());
            continue;
        }
        if raw.starts_with(":::") {
            let c = raw.chars().take_while(|ch| *ch == ':').count();
            if raw[c..].trim().is_empty() {
                if colons.last() == Some(&c) {
                    colons.pop();
                }
            } else {
                colons.push(c);
            }
            continue;
        }
        if colons.is_empty() {
            let level = raw.chars().take_while(|ch| *ch == '#').count();
            if (1..=6).contains(&level) && raw[level..].starts_with(' ') {
                count += 1;
                if count == n {
                    return Some(raw[level..].trim().to_string());
                }
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn balanced(rtf: &str) -> bool {
        let (mut depth, mut prev) = (0i32, ' ');
        for c in rtf.chars() {
            if prev != '\\' {
                if c == '{' { depth += 1 }
                if c == '}' { depth -= 1 }
            }
            prev = if prev == '\\' && c == '\\' { ' ' } else { c };
            if depth < 0 { return false }
        }
        depth == 0
    }

    #[test]
    fn markdown_to_rtf() {
        let msg = Msg {
            role: "assistant".into(),
            content: "# Título\nA senha é **batata{123}** `x\\y` ==ok== [Alta]{.hi} \
                      [Wi-fi › Rede](note:e718c90f-de8e-45dd-add4-d29a292e852e#s1) https://g1.com.\n\
                      - item *itálico*\n- [ ] caixa\n1. um\n> citação 😀\n| a | b |\n|---|---|\n| 1 | 2 |\n\
                      ::: tip Dica\ndentro\n:::\n```stats\n[{\"label\":\"L\",\"value\":\"9\"}]\n```\n\
                      ```chart\n{\"title\":\"T\",\"labels\":[\"a\"],\"series\":[{\"data\":[1]}]}\n```"
                .into(),
            status: String::new(),
            error: String::new(),
            created_at: "2026-12-07T21:10:09.12+00:00".into(),
            audio: false,
        };
        let doc = conversation(&[msg], "2026-12-07");
        assert!(balanced(&doc.rtf), "{}", doc.rtf);
        assert!(doc.rtf.is_ascii());
        assert!(doc.rtf.contains(r#"HYPERLINK "note:e718c90f-de8e-45dd-add4-d29a292e852e#s1""#));
        assert!(doc.rtf.contains(r"batata\{123\}"));
        let hrefs: Vec<_> = doc.links.iter().map(|(_, h)| h.as_str()).collect();
        assert_eq!(hrefs, ["note:e718c90f-de8e-45dd-add4-d29a292e852e#s1", "https://g1.com"]);
        assert!(balanced(&note("N", "---\ntitle: x\n---\n## A\ntexto\n:::: split\n::: panel P\n- a\n:::\n::::").rtf));
    }

    #[test]
    fn sections_match_the_app() {
        let body = "intro\n## Wi-fi\nx\n```\n## não\n```\n::: tip\n## nem\n:::\n## Contatos\n";
        assert_eq!(section_heading(body, 1).as_deref(), Some("Wi-fi"));
        assert_eq!(section_heading(body, 2).as_deref(), Some("Contatos"));
        assert_eq!(section_heading(body, 3), None);
    }
}
