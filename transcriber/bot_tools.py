"""Tools the assistant chat's model can call (bot_chat.answer runs the loop).

- get_todos: the user's to-do list from Supabase, in the order the app shows
  it, with when each item was created. worker.py supplies the rows.
- list_meetings / read_meeting / read_transcript: the user's meeting notes on
  this PC. Two sources:
    C:\\dev\\Meetings                 old Notion exports, "@April 10, 2026 1 21 PM <id>.md",
                                      summary on top and the transcript after a
                                      "Transcript" line
    C:\\dev\\Summaries\\summaries      newer ones, recording_YYYYMMDD_HHMMSS_summary.md,
                                      transcript in ..\\transcripts\\recording_*.txt
  (MEETING_DIRS / TRANSCRIPTS_DIR in .env override them.)
- add_todos, create_event, add_shopping_items, add_expenses, log_sleep: the
  voice-note assistant's actions (agent.py), without its confidence field:
  in the chat the user asks explicitly. save_pantry: what's in the kitchen
  (pantry_items, same as the "Cozinha" button on a voice note). worker.py
  checks and runs them (ToolContext.act) and keeps them on the reply so the
  app can undo them.

Try it without the app:

    .venv\\Scripts\\python.exe bot_tools.py list --days 7
    .venv\\Scripts\\python.exe bot_tools.py list --query MetroTech
    .venv\\Scripts\\python.exe bot_tools.py read recording_20261130_140139
    .venv\\Scripts\\python.exe bot_tools.py transcript recording_20261130_140139 --query Kalman
"""
from __future__ import annotations

import argparse
import copy
import json
import os
import re
import sys
import unicodedata
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any, Callable

import agent  # loads .env and puts C:\dev\locallama on sys.path
from locallm import tool

MEETING_DIRS = [Path(p) for p in (os.environ.get("MEETING_DIRS") or
                                  r"C:\dev\Meetings;C:\dev\Summaries\summaries").split(";") if p]
TRANSCRIPTS_DIR = Path(os.environ.get("TRANSCRIPTS_DIR") or r"C:\dev\Summaries\transcripts")

MEETING_CHARS = 12000      # one meeting summary sent to the model, at most
TRANSCRIPT_CHARS = 12000   # transcript excerpt, at most
LIST_LIMIT = 15
MAX_TODOS = 100            # get_todos items per call, at most

WEEKDAYS_PT = ["seg", "ter", "qua", "qui", "sex", "sáb", "dom"]

TOOLS = [
    tool("get_todos",
         "Lê a lista de afazeres (tarefas, eventos, prioridades) do usuário no app, na ordem "
         "em que aparecem (mais acima = mais importante), com a data em que cada item foi "
         "criado. Use sempre que ele perguntar sobre tarefas, afazeres, pendências, "
         "prioridades, agenda ou o que tem para fazer.",
         {"order": {"type": "string", "enum": ["app", "oldest"],
                    "description": "'app' = ordem do app (padrão, para prioridades e resumo "
                                   "do dia); 'oldest' = os que estão esperando há mais tempo "
                                   "(para 'o que está parado', 'o que esqueci')."},
          "limit": {"type": "integer",
                    "description": f"Quantos itens por página (padrão 40, máximo {MAX_TODOS})."},
          "page": {"type": "integer",
                   "description": "Página (padrão 1). Para ler a lista inteira: limit="
                                  f"{MAX_TODOS} e page=1, 2, 3..."},
          "search": {"type": "array", "items": {"type": "string"},
                     "description": "Procura na lista INTEIRA, um termo curto por item que você "
                                    "quer achar (['cachoeira', 'chá de bebê', 'projetor']). Use "
                                    "antes de editar vários: uma chamada só com todos."},
          "numbers": {"type": "array", "items": {"type": "integer"},
                      "description": "Números citados na última 'Análise completa' desta "
                                     "conversa ('o 37', 'os 66/67'): traz esses itens."}},
         required=[]),
    tool("list_meetings",
         "Lista as reuniões gravadas do usuário (resumos), mais recentes primeiro, com data, "
         "id e assuntos. Filtre por um dia, pelos últimos N dias e/ou por palavra-chave.",
         {"date": {"type": "string",
                   "description": "Um dia: 'today', 'yesterday', um dia da semana em inglês "
                                  "('friday' = a última sexta), ou YYYY-MM-DD. Vazio = qualquer."},
          "days_back": {"type": "integer",
                        "description": "Só os últimos N dias (0 = sem limite)."},
          "query": {"type": "string",
                    "description": "Palavra(s) a procurar no texto da reunião (pessoa, cliente, "
                                   "projeto). Vazio = todas."}},
         required=[]),
    tool("read_meeting",
         "Lê o resumo completo de uma reunião (itens de ação, progresso, decisões).",
         {"id": {"type": "string", "description": "O id dado por list_meetings"}}),
    tool("read_transcript",
         "Lê a transcrição literal de uma reunião. Só use quando o usuário pedir detalhes que "
         "não estão no resumo (o que alguém disse exatamente, um trecho específico).",
         {"id": {"type": "string", "description": "O id dado por list_meetings"},
          "query": {"type": "string",
                    "description": "Palavra(s) para trazer só os trechos onde aparecem "
                                   "(recomendado: transcrições são longas)."}},
         required=["id"]),
]


# --- Meetings ---


@dataclass
class Meeting:
    id: str
    path: Path
    at: datetime
    kind: str  # notion | summary

    def text(self) -> str:
        return self.path.read_text(encoding="utf-8", errors="replace")

    def summary(self) -> str:
        text = self.text()
        if self.kind == "notion":
            # The Notion export carries the transcript after a "Transcript" line.
            text = re.split(r"(?m)^Transcript\s*$", text, maxsplit=1)[0]
        return text.strip()


NOTION_NAME = re.compile(r"^@(\w+ \d{1,2}, \d{4}) (\d{1,2}) (\d{2}) (AM|PM)")
RECORDING_NAME = re.compile(r"recording_(\d{8})_(\d{6})")
DATE_NAME = re.compile(r"(\d{4})[_-](\d{2})[_-](\d{2})")


def _when(path: Path) -> datetime:
    name = path.name
    if m := NOTION_NAME.match(name):
        try:
            return datetime.strptime(f"{m[1]} {m[2]}:{m[3]} {m[4]}", "%B %d, %Y %I:%M %p")
        except ValueError:
            pass
    if m := RECORDING_NAME.search(name):
        return datetime.strptime(m[1] + m[2], "%Y%m%d%H%M%S")
    if m := DATE_NAME.search(name):
        try:
            return datetime(int(m[1]), int(m[2]), int(m[3]))
        except ValueError:
            pass
    return datetime.fromtimestamp(path.stat().st_mtime)


def meetings() -> list[Meeting]:
    found = []
    for folder in MEETING_DIRS:
        if not folder.is_dir():
            continue
        for path in folder.glob("*.md"):
            notion = path.name.startswith("@")
            # Ids short enough for a small model to copy back exactly.
            if m := RECORDING_NAME.search(path.name):
                mid = f"recording_{m[1]}_{m[2]}"
            elif notion:
                # Same-day exports share the hash's prefix; its end is unique.
                mid = "notion_" + path.stem.split()[-1][-8:]
            else:
                mid = path.stem
            found.append(Meeting(mid, path, _when(path), "notion" if notion else "summary"))
    return sorted(found, key=lambda m: m.at, reverse=True)


SKIP_HEADINGS = {"action items", "progress", "summary", "notes", "blockers", "next steps",
                 "decisions", "itens de ação"}


def topics(m: Meeting, limit: int = 5) -> str:
    """Section headings / bold labels: what the meeting was about."""
    out = []
    for line in m.summary().splitlines():
        line = line.strip()
        h = re.match(r"^#{2,4}\s+(.+)$", line) or re.match(r"^\*\*([^*]{3,60})\*\*:?$", line)
        if not h:
            continue
        label = re.sub(r"[*_`#]", "", h[1]).strip(" :")
        if label.lower() not in SKIP_HEADINGS and label not in out:
            out.append(label)
        if len(out) >= limit:
            break
    if out:
        return "; ".join(out)
    # No section headings: the first bullet says what it was about.
    for line in m.summary().splitlines():
        b = re.match(r"^\s*[-*]\s+(?:\[.\]\s*)?(.+)$", line)
        if b:
            text = re.sub(r"[*_`]|\[\d{2}:\d{2}:\d{2}\]", "", b[1]).strip()
            return text[:140] + ("..." if len(text) > 140 else "")
    return ""


def _fmt_dt(at: datetime) -> str:
    return f"{WEEKDAYS_PT[at.weekday()]} {at:%d/%m/%Y %H:%M}"


def _day(value: Any, today: date) -> date | None:
    # Same day words as the voice-note assistant (agent.resolve_day).
    return agent.resolve_day(value, today, future=False)


def list_meetings(date: str = "", days_back: int = 0, query: str = "",
                  today: date | None = None) -> str:
    today = today or datetime.now().date()
    items = meetings()
    if date:
        day = _day(date, today)
        if not day:
            return f"Data não entendida: {date!r}. Use YYYY-MM-DD."
        items = [m for m in items if m.at.date() == day]
    try:
        days_back = int(days_back or 0)
    except (TypeError, ValueError):
        days_back = 0
    if days_back > 0:
        start = today - timedelta(days=days_back)
        items = [m for m in items if m.at.date() >= start]
    words = [w.lower() for w in re.findall(r"\w{3,}", query or "")]
    if words:
        items = [m for m in items if all(w in m.text().lower() for w in words)]
    if not items:
        return "Nenhuma reunião encontrada com esses filtros."
    lines = [f"{len(items)} reunião(ões)" + (f", mostrando as {LIST_LIMIT} mais recentes"
                                             if len(items) > LIST_LIMIT else "") + ":"]
    for m in items[:LIST_LIMIT]:
        about = topics(m)
        lines.append(f"- id={m.id} | {_fmt_dt(m.at)}" + (f" | {about}" if about else ""))
    return "\n".join(lines)


def _find(mid: str) -> Meeting | None:
    mid = (mid or "").strip()
    for m in meetings():
        if m.id == mid or m.path.stem == mid or m.path.name == mid:
            return m
    return None


def read_meeting(id: str) -> str:
    m = _find(id)
    if not m:
        return f"Reunião {id!r} não encontrada. Use list_meetings para ver os ids."
    text = m.summary()
    if len(text) > MEETING_CHARS:
        text = text[:MEETING_CHARS] + "\n[... resumo cortado]"
    return f"Reunião de {_fmt_dt(m.at)} (id={m.id}):\n\n{text}"


def _transcript(m: Meeting) -> str | None:
    if m.kind == "notion":
        parts = re.split(r"(?m)^Transcript\s*$", m.text(), maxsplit=1)
        return parts[1].strip() if len(parts) > 1 else None
    base = TRANSCRIPTS_DIR / f"{m.id}.txt"
    if base.exists():
        return base.read_text(encoding="utf-8", errors="replace")
    # Only the two channels: put them together, ordered by timestamp.
    lines = []
    for side in ("mic", "system"):
        p = TRANSCRIPTS_DIR / f"{m.id}_{side}.txt"
        if p.exists():
            lines += p.read_text(encoding="utf-8", errors="replace").splitlines()
    return "\n".join(sorted(lines)) if lines else None


def read_transcript(id: str, query: str = "") -> str:
    m = _find(id)
    if not m:
        return f"Reunião {id!r} não encontrada. Use list_meetings para ver os ids."
    text = _transcript(m)
    if not text:
        return f"A reunião {m.id} não tem transcrição salva."
    words = [w.lower() for w in re.findall(r"\w{3,}", query or "")]
    if words:
        lines = text.splitlines()
        keep: set[int] = set()
        for i, line in enumerate(lines):
            if any(w in line.lower() for w in words):
                keep.update(range(max(0, i - 3), min(len(lines), i + 4)))
        if not keep:
            return f"'{query}' não aparece na transcrição de {m.id}."
        out, last = [], -2
        for i in sorted(keep):
            if i != last + 1:
                out.append("...")
            out.append(lines[i])
            last = i
        text = "\n".join(out)
    if len(text) > TRANSCRIPT_CHARS:
        text = text[:TRANSCRIPT_CHARS] + "\n[... transcrição cortada; peça um trecho com query]"
    return f"Transcrição de {_fmt_dt(m.at)} (id={m.id}):\n\n{text}"


# --- Todos ---


def _card(title: str) -> tuple[str, dict, str]:
    """(kind, meta, body), as lib/models/todo_card.dart parses a title."""
    text = (title or "").replace("\r\n", "\n")
    if text.startswith("---\n"):
        lines = text.split("\n")
        if "---" in lines[1:]:
            close = lines.index("---", 1)
            meta = {}
            for line in lines[1:close]:
                k, sep, v = line.partition(":")
                if sep and k.strip():
                    meta[k.strip()] = v.strip().strip("\"'")
            kind = meta.pop("type", "todo")
            if kind in ("event", "move"):
                return kind, meta, "\n".join(lines[close + 1:])
    return "todo", {}, text


def _created(value: str | None, today: date) -> str:
    if not value:
        return ""
    try:
        at = datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone()
    except ValueError:
        return ""
    d = at.date()
    age = (today - d).days
    if age <= 0:
        return "criado hoje"
    if age == 1:
        return "criado ontem"
    if age < 7:
        return f"criado {WEEKDAYS_PT[d.weekday()]} {d:%d/%m}"
    return f"criado {d:%d/%m}" + ("" if d.year == today.year else f"/{d.year}")


def _first_line(title: str) -> str:
    _, meta, body = _card(title)
    lines = body.strip().splitlines()
    return meta.get("title") or (lines[0] if lines else "?")


_URGENCY = re.compile(r"(!+)\s*\.?\s*$")


def urgency(kind: str, meta: dict, body: str) -> int:
    """0 (normal) to 4: the "!" at the very end of the text, as TodoCard.urgency
    in lib/models/todo_card.dart ("Pagar boleto!!." counts as 2)."""
    if kind == "move":
        return 0
    text = (meta.get("title") or body.rstrip()) if kind == "event" else body
    m = _URGENCY.search(text)
    return min(4, len(m.group(1))) if m else 0


def describe_todo(row: dict, categories: dict[str, str], today: date,
                  max_extra: int | None = 6) -> str:
    """max_extra: lines kept under the first one; None = all."""
    kind, meta, body = _card(row.get("title") or "")
    lines = [ln.strip() for ln in body.split("\n") if ln.strip()]
    if kind == "event":
        when = " ".join(x for x in (meta.get("date"), meta.get("start")) if x)
        head = f"Evento: {meta.get('title') or (lines[0] if lines else 'sem título')}" + (
            f" ({when})" if when else "")
        extra = lines if meta.get("title") else lines[1:]
    elif kind == "move":
        head = f"Levar de {meta.get('from') or '?'} para {meta.get('to') or '?'}"
        extra = lines
    else:
        head = lines[0] if lines else "(vazio)"
        extra = lines[1:]
    tags = []
    level = 0 if row.get("is_completed") else urgency(kind, meta, body)
    if level:
        tags.append(f"urgência {level}/4 ({'!' * level})")
    if row.get("today_on") == today.isoformat():
        tags.append("fixado para hoje")
    if meta.get("repeat") == "daily":
        tags.append("diário")
    elif meta.get("repeat") == "monthly":
        tags.append("mensal")
    if categories.get(row.get("category_id") or ""):
        tags.append(f"categoria: {categories[row['category_id']]}")
    # A repeating item is re-created every day/month in effect: its age says nothing.
    created = "" if meta.get("repeat") else _created(row.get("created_at"), today)
    if created:
        tags.append(created)
    out = head + (f" [{', '.join(tags)}]" if tags else "")
    return out + "".join(f"\n   {ln}" for ln in extra[:max_extra])


def sort_todos(rows: list[dict], today: date) -> list[dict]:
    """TodoRepository.getTodos order: open first, '@today' pins, then the
    manual order, newest first on ties."""
    def key(r):
        created = r.get("created_at") or ""
        return (bool(r.get("is_completed")), r.get("today_on") != today.isoformat(),
                r.get("sort_order") or 0, _neg(created))
    return sorted(rows, key=key)


def is_daily(row: dict) -> bool:
    """A 'repeat: daily' event (TodoCard.isDaily): the daily routine."""
    kind, meta, _ = _card(row.get("title") or "")
    return kind == "event" and meta.get("repeat") == "daily"


def _neg(s: str) -> tuple:
    return tuple(-ord(c) for c in s)


def _norm(s: str) -> str:
    """Lower case, no accents or punctuation, for comparing texts."""
    s = unicodedata.normalize("NFKD", s.casefold())
    return re.sub(r"[^\w ]+", " ", "".join(c for c in s if not unicodedata.combining(c))).strip()


def as_list(value: Any) -> list:
    """A list argument, also when the model wrote it as a JSON string or
    gave a single value."""
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except ValueError:
            pass
    if value in (None, ""):
        return []
    return value if isinstance(value, list) else [value]


def as_numbers(value: Any) -> list[int]:
    """[37, "66/67", "72-81"] -> every number, ranges expanded."""
    out: list[int] = []
    for part in as_list(value):
        for a, b in re.findall(r"(\d+)(?:\s*[-–]\s*(\d+))?", str(part)):
            lo, hi = int(a), int(b or a)
            out += range(lo, hi + 1) if lo <= hi < lo + 100 else [lo]
    return list(dict.fromkeys(out))


REF_CHARS = 6
SEARCH_HITS = 8      # items per search term, at most
LOOKUP_EXTRA = 12    # description lines shown for an item looked up


def todo_ref(row: dict) -> str:
    """Short stable name of a todo ('#a1b2c3'): positions change with every
    edit, this doesn't."""
    return "#" + str(row["id"]).replace("-", "")[:REF_CHARS]


def search_todos(rows: list[dict], categories: dict[str, str], terms: list, today: date) -> str:
    """The open items matching each term, in the title or description."""
    open_ = [r for r in sort_todos(rows, today) if not r.get("is_completed")]
    texts = [(r, _norm(r.get("title") or "").split()) for r in open_]
    out, shown = [], set()
    for term in terms:
        words = [w for w in _norm(str(term)).split() if len(w) > 2] or _norm(str(term)).split()
        if not words:
            continue
        scored = [(sum(any(t.startswith(w) for t in toks) for w in words), r) for r, toks in texts]
        best = max((n for n, _ in scored), default=0)
        # Every word, or else the items with most of them.
        hits = [r for n, r in scored if n == best and n * 2 >= len(words) and n]
        out.append(f"\n'{term}': " + (f"{len(hits)} item(ns)" if hits else "nada encontrado"))
        for r in hits[:SEARCH_HITS]:
            ref = todo_ref(r)
            out.append(f"{ref} (já listado acima)" if ref in shown
                       else f"{ref} {describe_todo(r, categories, today, LOOKUP_EXTRA)}")
            shown.add(ref)
        if len(hits) > SEARCH_HITS:
            out.append(f"... e mais {len(hits) - SEARCH_HITS}; use um termo mais específico.")
    return "\n".join(out).strip() or "Nenhum termo de busca."


def numbered_todos(rows: list[dict], categories: dict[str, str], ids: list[str],
                   numbers: list[int], today: date) -> str:
    """Items by their number in the chat's last full review (ids, in order)."""
    if not ids:
        return ("Não tenho os números de uma Análise completa desta conversa. Ache os itens "
                "pelo nome, com search.")
    by_id = {r["id"]: r for r in rows if not r.get("is_completed")}
    out = ["Itens pelos números da última Análise completa:"]
    for n in numbers:
        row = by_id.get(ids[n - 1]) if 1 <= n <= len(ids) else None
        if row:
            out.append(f"{n} = {todo_ref(row)} {describe_todo(row, categories, today, LOOKUP_EXTRA)}")
        else:
            out.append(f"{n} = " + ("já concluído ou apagado" if 1 <= n <= len(ids)
                                    else "não existe na análise"))
    return "\n".join(out)


def todos_text(rows: list[dict], categories: dict[str, str], now: datetime | None = None,
               limit: int = 40, order: str = "app", page: int = 1, refs: bool = False) -> str:
    """order: 'app' (as on screen) or 'oldest' (longest-waiting first, for
    "what's been sitting there"; repeating items left out). refs: put each
    item's todo_ref() in front, for the edit tools (rows need their id)."""
    now = now or datetime.now().astimezone()
    today = now.date()
    start_of_day = datetime.combine(today, datetime.min.time()).astimezone()

    def done_today(r):
        try:
            at = datetime.fromisoformat((r.get("completed_at") or "").replace("Z", "+00:00"))
            return at.astimezone() >= start_of_day
        except ValueError:
            return False

    try:
        limit = max(1, min(MAX_TODOS, int(limit or 40)))
    except (TypeError, ValueError):
        limit = 40
    try:
        page = max(1, int(page or 1))
    except (TypeError, ValueError):
        page = 1
    rows = sort_todos(rows, today)
    open_ = [r for r in rows if not r.get("is_completed")]
    done = [r for r in rows if r.get("is_completed") and done_today(r)]
    if order == "oldest":
        open_ = sorted((r for r in open_ if "repeat:" not in (r.get("title") or "")),
                       key=lambda r: r.get("created_at") or "")
        how = "os mais antigos primeiro (há mais tempo esperando)"
        done = []
    else:
        how = "na ordem em que aparecem no app"
    # The daily routine ("@daily" events) comes back every day and would crowd
    # out the real tasks: listed apart, after them, in one short line.
    daily = [r for r in open_ if is_daily(r)]
    open_ = [r for r in open_ if not is_daily(r)]
    out = [f"{len(open_)} afazeres e eventos em aberto, {how} "
           f"(hoje é {WEEKDAYS_PT[today.weekday()]} {today:%d/%m/%Y}):"]
    if not open_:
        out.append("(nenhum)")
    start = (page - 1) * limit
    for i, r in enumerate(open_[start:start + limit], start + 1):
        out.append(f"{i}. {todo_ref(r) + ' ' if refs else ''}{describe_todo(r, categories, today)}")
    left = len(open_) - start - limit
    if left > 0:
        out.append(f"... e mais {left} itens abaixo"
                   + (f" (page={page + 1} com o mesmo limit e order)." if refs else "."))
    elif open_ and start >= len(open_):
        out.append("(não há mais itens: a lista acabou na página anterior)")
    if page > 1:
        return "\n".join(out)
    if daily:
        out.append("\nRotina diária (eventos que repetem todo dia; menos "
                   "prioritária que os itens acima): "
                   + "; ".join(_first_line(r.get("title") or "") for r in daily))
    if done:
        out.append("\nJá concluídos hoje:")
        out += [f"- {_first_line(r.get('title') or '')}" for r in done[:20]]
    return "\n".join(out)


# --- Dispatch ---


# --- Actions (run by worker.py) ---

ACTIONS = {"add_todos", "create_event", "add_shopping_items", "add_expenses", "log_sleep",
           "save_pantry", "log_habit", "log_weight", "log_meter",
           "complete_todo", "pin_todo", "move_todo", "archive_todo",
           "edit_todos", "merge_todos",
           "save_note", "append_note",
           "log_dose", "log_health_event", "end_health_event", "save_medication"}

# Questions that need live data. If the model answers one of these without
# calling any tool (the 9B sometimes invents news or numbers), bot_chat
# sends it back once, naming the tool.
NEEDS_TOOL = [
    # Only offered when the message has photos (ToolContext.receipt).
    (re.compile(r"(cupo|nota fiscal|nfc?-?e\b|recibo).*(salv|registr|lan[çc]|guard|adicion|"
                r"coloc|bota|p[õo]e|compras|gastos)|(salv|registr|lan[çc]|guard|adicion|coloc|"
                r"bota|p[õo]e)\w*\b.*(cupo|nota fiscal|nfc?-?e\b|recibo)", re.I | re.S),
     "save_receipt"),
    (re.compile(r"o que (voc[êe] )?(sabe|pode|consegue) fazer|suas (fun[çc][õo]es|habilidades)"
                r"|what can you do", re.I), "list_capabilities"),
    (re.compile(r"not[íi]cia|news|manchete", re.I), "get_news"),
    (re.compile(r"cozinha|despensa|geladeira|cozinho|cozinhar|receita", re.I), "get_pantry"),
    (re.compile(r"rem[ée]dio|medicamento|comprimido|farm[áa]cia|\bbula\b|sintoma|"
                r"efeitos? colatera|dor(es)? de cabe[çc]a", re.I), "get_pharmacy"),
    (re.compile(r"h[áa]bito", re.I), "get_habits"),
    (re.compile(r"reuni[ãa]o|reuni[õo]es|meeting", re.I), "list_meetings"),
    (re.compile(r"(nas|minhas|segundo as|pelas) notas|o que (eu )?anotei", re.I), "search_notes"),
    (re.compile(r"\b(sono|dormi|dormindo|peso|academia|treino|consumo)\b", re.I), "get_trends"),
    (re.compile(r"afazer|tarefa|pend[êe]ncia|prioridade|to-?do", re.I), "get_todos"),
]


def bulk_todo_request(text: str) -> bool:
    """Several edit instructions anchored to cards or a numbered review."""
    return bool(re.search(r"\b(?:cards?|afazeres|tarefas|duplicados|item \d+|os \d+/\d+)\b",
                          text, re.I) and
                len(re.findall(r"\b(?:anota|junta|atualiza|ajusta|apaga|adiciona|transforma|"
                               r"substitui|conclui|elimina|muda|converte)\b", text, re.I)) >= 2)


def needed_tool(text: str, available: set[str]) -> str | None:
    if "get_todos" in available and "edit_todos" in available and bulk_todo_request(text):
        return "get_todos"
    for pattern, name in NEEDS_TOOL:
        if name in available and pattern.search(text or ""):
            return name
    return None


# Documents and slides (bot_files.py), run by worker.py through ToolContext.files.
FILES = {"create_document", "create_slides", "edit_file", "list_files"}

FILE_TOOLS = [
    tool("create_document",
         "Cria um documento (HTML + PDF, anexado à resposta e salvo no PC) sobre um tema: "
         "relatório, resumo, plano, guia, lista. Antes, junte com as outras ferramentas os "
         "dados que ele deve ter (reuniões, afazeres, gastos...).",
         {"title": {"type": "string"},
          "brief": {"type": "string",
                    "description": "TUDO que o documento deve conter: assunto, seções, e os "
                                   "dados/fatos já coletados (quem escreve não vê esta conversa)."}}),
    tool("create_slides",
         "Cria uma apresentação de slides (PDF 16:9 anexado, JSON salvo no PC para editar "
         "depois).",
         {"title": {"type": "string"},
          "brief": {"type": "string",
                    "description": "TUDO que os slides devem ter: público, tópicos, quantos "
                                   "slides, dados e fatos (quem monta não vê esta conversa)."}}),
    tool("edit_file",
         "Altera um documento ou apresentação que você já criou e gera de novo (nova versão "
         "anexada). 'muda o slide 3', 'acrescenta uma seção sobre X'.",
         {"file": {"type": "string",
                   "description": "id (de list_files) ou parte do título; vazio = o último criado"},
          "instructions": {"type": "string", "description": "As mudanças, bem específicas"}},
         required=["instructions"]),
    tool("list_files",
         "Lista os documentos e apresentações que você já criou (título, id, onde está no PC).",
         {}, required=[]),
]

LIST_CAPABILITIES = tool(
    "list_capabilities",
    "O que você consegue fazer por ele, por área. Use quando ele perguntar o que você sabe "
    "ou pode fazer, ou pedir ajuda/sugestões.", {}, required=[])

# For list_capabilities: which area each tool belongs to.
AREAS = [
    ("Afazeres", ["get_todos", "add_todos", "create_event", "complete_todo", "pin_todo",
                  "move_todo", "archive_todo", "edit_todos", "merge_todos"]),
    ("Hábitos e saúde", ["get_habits", "log_habit", "log_sleep", "log_weight", "get_trends"]),
    ("Farmácia e sintomas", ["get_pharmacy", "read_leaflet", "log_dose", "log_health_event",
                             "end_health_event", "save_medication"]),
    ("Compras, gastos e casa", ["add_shopping_items", "add_expenses", "save_receipt",
                                "log_meter"]),
    ("Cozinha", ["get_pantry", "get_recipes", "save_pantry"]),
    ("Reuniões", ["list_meetings", "read_meeting", "read_transcript"]),
    ("Notícias", ["get_news"]),
    ("Documentos e slides", ["create_document", "create_slides", "edit_file", "list_files"]),
    ("Notas", ["search_notes", "read_note", "save_note", "append_note"]),
]


def capabilities_text(tools: list[dict]) -> str:
    by_name = {t["function"]["name"]: t["function"]["description"] for t in tools}
    out = ["Ferramentas disponíveis agora, por área (organize isso para ele em tópicos "
           "curtos, com um exemplo de pedido para cada área; não liste nomes de ferramentas):"]
    for area, names in AREAS:
        items = [f"  - {n}: {by_name[n].split('. ')[0]}" for n in names if n in by_name]
        if items:
            out.append(f"{area}:\n" + "\n".join(items))
    out.append("Também: conversa livre, explicações, ideias e textos, e formatação rica no "
               "chat (tabelas, gráficos, números de destaque).")
    return "\n".join(out)


# Receipts from a photo in the chat, run by worker.py through ToolContext.receipt
# (migration 059): queued like Compras > Cupons, the items arrive later.
SAVE_RECEIPT = tool(
    "save_receipt",
    "Salva nas compras os itens de um cupom fiscal / nota / recibo que ele mandou em foto. "
    "A leitura dos itens é feita à parte (mesma do app, em Compras > Cupons) e o resultado "
    "chega numa mensagem nova nesta conversa daqui a pouco.",
    {"fotos": {"type": "array", "items": {"type": "integer"},
               "description": "Números das fotos ([Foto N]) que são cupons, um cupom por foto. "
                              "Vazio = as fotos da mensagem mais recente."}},
    required=[])


# The user's notes (bot_notes.py), run by worker.py through ToolContext.notes.
NOTES = {"search_notes", "read_note"}

NOTE_TOOLS = [
    tool("search_notes",
         "Procura nas notas dele (as marcadas com estrela, por padrão) e traz os trechos com "
         "o link de cada um. Use para qualquer pergunta sobre algo que ele pode ter anotado: "
         "senhas de wi-fi, contatos, números, configurações, como fazer algo, decisões.",
         {"query": {"type": "string", "description": "Palavras-chave do que procurar"},
          "scope": {"type": "string", "enum": ["starred", "all"],
                    "description": "'starred' (padrão) = só as com estrela; 'all' = todas"}},
         required=["query"]),
    tool("read_note", "Lê uma nota inteira, seção por seção, com os links para citar.",
         {"note": {"type": "string", "description": "id, link note:... ou o título"}}),
]

NOTE_ACTIONS = [
    tool("save_note",
         "Cria uma nota nova (aba Chat > Notas) quando ele pedir para anotar/guardar/salvar "
         "uma informação numa nota. Markdown; pode usar ::: tip / ::: warn ... ::: para "
         "destacar.",
         {"title": {"type": "string"},
          "content": {"type": "string", "description": "O texto da nota, completo"},
          "starred": {"type": "boolean",
                      "description": "true se ele quiser que você consulte depois "
                                     "('importante', 'lembra disso')"}},
         required=["content"]),
    tool("append_note", "Acrescenta texto no fim de uma nota que já existe.",
         {"note": {"type": "string", "description": "O título (ou id) da nota"},
          "content": {"type": "string"}}),
]

# Read tools answered by worker.py through ToolContext.read (bot_data.py,
# bot_health.py).
READS = {"get_pantry", "get_recipes", "get_trends", "get_news", "get_pharmacy", "read_leaflet"}

READ_TOOLS = [
    tool("get_pharmacy",
         "A farmácia da casa: remédios e quanto resta, validade, quem tomou o quê e quando, e "
         "os sintomas, doenças e efeitos colaterais de cada pessoa. Use para qualquer pergunta "
         "sobre remédios, dores, doenças ou padrões de saúde.",
         {"days": {"type": "integer",
                   "description": "Doses e sintomas dos últimos N dias (padrão 30; use 90 ou "
                                  "mais para procurar padrões)"},
          "person": {"type": "string",
                     "description": "Só uma pessoa ('Eu' = o usuário); vazio = todas"}},
         required=[]),
    tool("read_leaflet",
         "Lê a bula do fabricante salva num remédio da farmácia. Use para dose, intervalo, "
         "interações, contraindicações e efeitos colaterais, em vez de responder de memória.",
         {"medication": {"type": "string", "description": "Nome do remédio"},
          "query": {"type": "string",
                    "description": "O assunto, em palavras da bula ('reações adversas', "
                                   "'interações álcool', 'posologia')"}},
         required=["medication"]),
    tool("get_pantry",
         "O que tem na cozinha/despensa dele (salvo pelo app). Cada envio soma ao anterior, "
         "com data e hora; decida pela data o que ainda deve ter. Use para 'o que tem na "
         "cozinha', 'o que eu cozinho hoje', receitas e sucos com o que tem.",
         {"days": {"type": "integer",
                   "description": "Últimos N dias (padrão 30)"}},
         required=[]),
    tool("get_recipes",
         "As receitas salvas no app (nome, tempo, ingredientes). Use junto com get_pantry para "
         "sugerir o que cozinhar; você também pode inventar receitas com o que tem.",
         {"query": {"type": "string", "description": "Parte do nome; vazio = todas"}},
         required=[]),
    tool("get_trends",
         "Histórico e tendência de sono, peso, academia, água ou energia (luz) num período: "
         "médias, mínimos/máximos, comparação com a semana anterior, consumo e custo.",
         {"metric": {"type": "string", "enum": ["sleep", "weight", "gym", "water", "energy"]},
          "days": {"type": "integer", "description": "Últimos N dias (padrão 30)"}},
         required=["metric"]),
    tool("get_news",
         "Notícias de hoje do g1 Maranhão (as mesmas da folha impressa de afazeres). Ao "
         "mostrar, liste com o link de cada uma.",
         {"limit": {"type": "integer", "description": "Quantas (padrão 8)"}},
         required=[]),
]

_PERSON = {"type": "string",
           "description": "Nome da pessoa; omita se foi o próprio usuário"}
_DATE = {"type": "string",
         "description": "OBRIGATÓRIO quando não foi hoje: 'yesterday', '-2', 'friday' (a "
                        "última) ou YYYY-MM-DD"}
_TIME = {"type": "string", "description": "HH:MM (24h), se ele disse; omita se foi agora"}

EDIT_TOOLS = [
    tool("log_dose",
         "Registra que alguém da casa tomou um remédio da farmácia e desconta do estoque. "
         "'Tomei uma dipirona', 'a Ana tomou 20 gotas às 8h'.",
         {"medication": {"type": "string", "description": "Nome do remédio"},
          "amount": {"type": "number",
                     "description": "Comprimidos, ml ou gotas; omita se ele não disse"},
          "person": _PERSON, "date": _DATE, "time": _TIME,
          "place": {"type": "string",
                    "description": "De qual caixa, só se ele disse: o lugar ('bolsa') ou "
                                   "'Caixa 2'"},
          "reason": {"type": "string", "description": "Para quê, se ele disse"}},
         required=["medication"]),
    tool("log_health_event",
         "Registra um sintoma, uma doença ou um efeito colateral de alguém da casa. 'Estou com "
         "dor de cabeça', 'a Ana gripou ontem', 'o remédio me deu enjoo'.",
         {"title": {"type": "string", "description": "Curto: 'Dor de cabeça', 'Gripe'"},
          "kind": {"type": "string", "enum": ["sintoma", "doenca", "efeito"],
                   "description": "'efeito' = efeito colateral de um remédio"},
          "severity": {"type": "string", "enum": ["leve", "média", "forte"],
                       "description": "Só se ele disse"},
          "person": _PERSON, "date": _DATE, "time": _TIME,
          "medication": {"type": "string",
                         "description": "Só para 'efeito': o remédio suspeito"},
          "notes": {"type": "string"}},
         required=["title", "kind"]),
    tool("end_health_event",
         "Marca que um sintoma ou doença registrado passou ('a dor de cabeça passou').",
         {"title": {"type": "string"}, "person": _PERSON, "date": _DATE, "time": _TIME},
         required=["title"]),
    tool("save_medication",
         "Cadastra um remédio na farmácia ou, se já existe, acrescenta outra caixa ou frasco "
         "dele ('comprei mais 20 dipironas'). Serve para fotos da caixa: copie só o que dá "
         "para ler.",
         {"name": {"type": "string", "description": "Nome, sem a concentração"},
          "form": {"type": "string",
                   "enum": ["comprimido", "capsula", "liquido", "gotas", "outro"]},
          "strength": {"type": "string", "description": "Concentração: '500 mg'"},
          "active_ingredient": {"type": "string"},
          "stock": {"type": "number",
                    "description": "Quanto tem na caixa: unidades, ou ml para liquido e gotas"},
          "place": {"type": "string", "description": "Onde a caixa fica, se ele disse"},
          "expires_on": {"type": "string",
                         "description": "Validade YYYY-MM-DD; só mês/ano = último dia do mês"}},
         required=["name"]),
    tool("log_weight", "Registra o peso dele agora (aba Peso). 'Pesei 82,4' -> 82.4.",
         {"weight_kg": {"type": "number"}}),
    tool("log_meter",
         "Registra a leitura do medidor de luz (kWh) ou água (m³): o número acumulado do "
         "visor, não o consumo. 'Luz deu 12345' -> energy, 12345.",
         {"kind": {"type": "string", "enum": ["energy", "water"]},
          "value": {"type": "number"}}),
    tool("complete_todo", "Marca um afazer aberto como feito ('já paguei a luz').",
         {"todo": {"type": "string", "description": "O texto do afazer, como na lista"}}),
    tool("pin_todo", "Fixa um afazer para hoje (topo da lista), ou desafixa com pinned=false.",
         {"todo": {"type": "string", "description": "O texto do afazer, como na lista"},
          "pinned": {"type": "boolean", "description": "Padrão true"}},
         required=["todo"]),
    tool("move_todo", "Move um afazer para o topo ou para o fim da lista.",
         {"todo": {"type": "string", "description": "O texto do afazer, como na lista"},
          "position": {"type": "string", "enum": ["top", "bottom"]}}),
    tool("archive_todo",
         "Apaga (arquiva) um afazer que não faz mais sentido. Só quando ele pedir para "
         "apagar/remover/tirar da lista.",
         {"todo": {"type": "string", "description": "O texto do afazer, como na lista"}}),
    tool("edit_todos",
         "Altera VÁRIOS afazeres de uma vez (ou um só): mudar o texto, a descrição, a data ou a "
         "urgência, concluir, apagar, fixar, mover. Ponha todas as mudanças do pedido numa "
         "chamada só, uma por afazer. O que não for citado na mudança fica como está.",
         {"changes": {"type": "array", "items": {
             "type": "object",
             "properties": {
                 "todo": {"type": "string",
                          "description": "O código #xxxxxx dado por get_todos (preferível) ou o "
                                         "texto do afazer"},
                 "action": {"type": "string",
                            "enum": ["edit", "complete", "archive", "pin", "unpin", "top",
                                     "bottom"],
                            "description": "Padrão 'edit' (só os campos abaixo). 'archive' = "
                                           "apagar, só se ele pediu"},
                 "text": {"type": "string",
                          "description": "Novo título, em uma linha (a descrição continua). Com "
                                         "várias linhas, troca o texto inteiro"},
                 "add_notes": {"type": "string",
                               "description": "Acrescenta isto no fim da descrição"},
                 "notes": {"type": "string", "description": "Troca a descrição inteira por isto"},
                 "date": {"type": "string",
                          "description": "Nova data: YYYY-MM-DD, 'tomorrow', 'friday'... Um "
                                         "afazer sem data vira evento. 'none' tira a data"},
                 "start": {"type": "string", "description": "Hora HH:MM; 'none' tira"},
                 "end": {"type": "string", "description": "Hora final HH:MM; 'none' tira"},
                 "urgency": {"type": "integer", "description": "0 a 4, só se ele pediu"}},
             "required": ["todo"]}}}),
    tool("merge_todos",
         "Junta afazeres repetidos ou relacionados num só, mantendo o texto e a descrição de "
         "todos; os outros saem da lista. Vários grupos numa chamada só.",
         {"groups": {"type": "array", "items": {
             "type": "object",
             "properties": {
                 "todos": {"type": "array", "items": {"type": "string"},
                           "description": "Dois ou mais: códigos #xxxxxx de get_todos "
                                          "(preferível) ou textos. O primeiro é o que fica"},
                 "text": {"type": "string",
                          "description": "Título do afazer final, em uma linha; omita para manter "
                                         "o do primeiro"},
                 "add_notes": {"type": "string",
                               "description": "Anotação nova para pôr na descrição, se ele pediu"}},
             "required": ["todos"]}}}),
]


PERIOD_GOAL = {"daily": "por dia", "weekly": "por semana", "monthly": "por mês"}


def log_habit_tool(habits: list[dict]) -> dict:
    """habits: rows from worker.fetch_habits (name, goal, unit, period)."""
    name: dict = {"type": "string", "description": "O nome do hábito, exatamente como na lista"}
    if habits:
        name["enum"] = [h["name"] for h in habits]
    goals = "; ".join(f"{h['name']}: meta {_num(float(h.get('goal_target') or 1))} "
                      f"{habit_unit(h)} {PERIOD_GOAL.get(h.get('period'), 'por dia')}"
                      for h in habits)
    if not goals:
        goals = "consulte get_habits para ver os nomes e as metas"
    return tool(
        "log_habit",
        "Marca que o usuário fez um dos hábitos dele (aba Eu > Hábitos). Sem 'amount', "
        "completa a meta do período; com 'amount', registra só essa quantidade, na unidade "
        f"do hábito. Hábitos: {goals}.",
        {"habit": name,
         "amount": {"type": "number",
                    "description": "OBRIGATÓRIO quando ele disse quanto fez ('corri 3 km' -> 3, "
                                   "'20 minutos' -> 20, '2 copos' -> 2), na unidade do hábito. "
                                   "Omita só quando ele disse que fez/completou sem quantidade."},
         "date": {"type": "string",
                  "description": "OBRIGATÓRIO quando não foi hoje: 'ontem' -> 'yesterday', "
                                 "'anteontem' -> '-2', 'sexta' -> 'friday' (a última), ou "
                                 "YYYY-MM-DD. Omita só se foi hoje."}},
        required=["habit"])


GET_HABITS = tool(
    "get_habits",
    "Lê os hábitos do usuário (aba Eu > Hábitos) com a meta e quanto já fez no período "
    "atual (hoje, esta semana ou este mês). Use para 'o que falta dos meus hábitos', ou "
    "antes de log_habit se não tiver certeza de qual é o hábito.",
    {}, required=[])


# --- Habits (rows from worker.py) ---

def habit_period(h: dict, day: date) -> tuple[date, date]:
    """[start, end) of the habit's period containing day; weeks start on
    Monday (same as lib/models/habit.dart)."""
    period = h.get("period") or "daily"
    if period == "weekly":
        start = day - timedelta(days=day.weekday())
        return start, start + timedelta(days=7)
    if period == "monthly":
        start = day.replace(day=1)
        nxt = (start + timedelta(days=32)).replace(day=1)
        return start, nxt
    return day, day + timedelta(days=1)


def habit_unit(h: dict) -> str:
    if h.get("goal_type") == "duration":
        return "min"
    return h.get("goal_unit") or "vezes"


def _num(v: float) -> str:
    return f"{v:g}"


def habit_done(h: dict, logs: list[dict], day: date) -> float:
    start, end = habit_period(h, day)
    return sum(float(l["value"]) for l in logs
               if l["habit_id"] == h["id"] and start.isoformat() <= l["log_date"] < end.isoformat())


PERIOD_PT = {"daily": "hoje", "weekly": "esta semana", "monthly": "este mês"}


def habits_text(habits: list[dict], logs: list[dict], today: date) -> str:
    if not habits:
        return "O usuário não tem hábitos cadastrados."
    lines = [f"Hábitos (hoje é {today:%d/%m}):"]
    for h in habits:
        goal = float(h.get("goal_target") or 1)
        done = habit_done(h, logs, today)
        state = "completo" if done >= goal else f"faltam {_num(goal - done)}"
        lines.append(f"- {h['name']}: {_num(done)}/{_num(goal)} {habit_unit(h)} "
                     f"{PERIOD_PT.get(h.get('period'), 'hoje')} ({state})")
    return "\n".join(lines)

SAVE_PANTRY = tool(
    "save_pantry",
    "Acrescenta à cozinha/despensa o que o usuário diz que tem (ingredientes, comidas), para "
    "as receitas; soma aos envios anteriores, não substitui. Mesmo um ou dois itens soltos. "
    "Só quando ele disser o que TEM em casa, não o que precisa comprar.",
    {"items": {"type": "array",
               "items": {"type": "object",
                         "properties": {"nome": {"type": "string"},
                                        "quantidade": {"type": "string",
                                                       "description": "Se dita; senão omita"}},
                         "required": ["nome"]}}})


def action_tools(categories: list[str]) -> list[dict]:
    """agent.py's tools minus confidence, plus save_pantry."""
    out = []
    for t in agent.build_tools(categories):
        t = copy.deepcopy(t)
        params = t["function"]["parameters"]
        params["properties"].pop("confidence", None)
        params["required"] = [r for r in params.get("required", []) if r != "confidence"]
        out.append(t)
    return out + [SAVE_PANTRY]


@dataclass
class ToolContext:
    """What the worker plugs in. get_todos(order, limit, page=, search=,
    numbers=) -> text; act(name, args) -> text for the model (what was done,
    or why not). Without act the model only gets the read-only tools."""
    get_todos: Callable[..., str] = (
        lambda *_, **__: "A lista de afazeres não está disponível agora.")
    act: Callable[[str, dict], str] | None = None
    categories: list[str] = field(default_factory=list)
    # Habit rows (for log_habit's enum and goals) and get_habits() -> text.
    habits: list[dict] = field(default_factory=list)
    get_habits: Callable[[], str] | None = None
    # read(name, args) -> text, for READS (pantry, recipes, trends, news).
    read: Callable[[str, dict], str] | None = None
    # files(name, args) -> text, for FILES (documents and slides).
    files: Callable[[str, dict], str] | None = None
    # notes(name, args) -> text, for NOTES (search_notes, read_note).
    notes: Callable[[str, dict], str] | None = None
    # receipt(args) -> text, for save_receipt; only set when the chat has photos.
    receipt: Callable[[dict], str] | None = None

    def tools(self) -> list[dict]:
        out = list(TOOLS)
        if self.get_habits:
            out.append(GET_HABITS)
        if self.read:
            out += READ_TOOLS
        if self.act:
            out += action_tools(self.categories) + EDIT_TOOLS
            if self.receipt:
                out.append(SAVE_RECEIPT)
            if self.habits or self.get_habits:
                out.append(log_habit_tool(self.habits))
        if self.files:
            out += FILE_TOOLS
        if self.notes:
            out += NOTE_TOOLS
            if self.act:
                out += NOTE_ACTIONS
        return out + [LIST_CAPABILITIES]


def run(name: str, args: dict, ctx: ToolContext) -> str:
    """Execute one tool call."""
    args = args if isinstance(args, dict) else {}
    if "_raw" in args:  # locallm couldn't parse the arguments
        return (f"Nada feito: os argumentos de {name} vieram cortados ou inválidos. Chame de novo; "
                "se forem muitos itens, divida em duas chamadas.")
    try:
        if name in ACTIONS:
            if ctx.act is None:
                return "Não dá para alterar o app por aqui agora."
            return ctx.act(name, args)
        if name == "list_capabilities":
            return capabilities_text(ctx.tools())
        if name == "save_receipt":
            return ctx.receipt(args) if ctx.receipt else "Não há foto de cupom nesta conversa."
        if name in FILES:
            return ctx.files(name, args) if ctx.files else "Documentos indisponíveis agora."
        if name in NOTES:
            return ctx.notes(name, args) if ctx.notes else "Notas indisponíveis agora."
        if name in READS:
            return ctx.read(name, args) if ctx.read else "Indisponível agora."
        if name == "get_habits":
            return ctx.get_habits() if ctx.get_habits else "Hábitos indisponíveis agora."
        if name == "get_todos":
            order = "oldest" if args.get("order") == "oldest" else "app"
            return ctx.get_todos(order, args.get("limit") or 40, page=args.get("page") or 1,
                                 search=as_list(args.get("search")),
                                 numbers=as_numbers(args.get("numbers")))
        if name == "list_meetings":
            return list_meetings(args.get("date") or "", args.get("days_back") or 0,
                                 args.get("query") or "")
        if name == "read_meeting":
            return read_meeting(args.get("id") or "")
        if name == "read_transcript":
            return read_transcript(args.get("id") or "", args.get("query") or "")
        return f"Ferramenta desconhecida: {name}"
    except Exception as e:  # noqa: BLE001 - the model gets the error and can say so
        return f"Erro em {name}: {e}"


def main() -> None:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    ls = sub.add_parser("list")
    ls.add_argument("--date", default="")
    ls.add_argument("--days", type=int, default=0)
    ls.add_argument("--query", default="")
    rd = sub.add_parser("read")
    rd.add_argument("id")
    tr = sub.add_parser("transcript")
    tr.add_argument("id")
    tr.add_argument("--query", default="")
    a = ap.parse_args()
    if a.cmd == "list":
        print(list_meetings(a.date, a.days, a.query))
    elif a.cmd == "read":
        print(read_meeting(a.id))
    else:
        print(read_transcript(a.id, a.query))


if __name__ == "__main__":
    main()
