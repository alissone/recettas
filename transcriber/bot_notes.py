"""The user's notes (migration 055) for the assistant chat.

Retrieval is over STARRED notes: each note is split into sections at its
top-level headings, exactly as lib/widgets/note_markdown.dart does (outside
code fences and ::: blocks; section 0 is whatever comes before the first
heading). A section is cited as note:<id>#s<n>, and the app opens that note
scrolled to that section.

Search is keyword scoring (accent-folded, crude stemming, rarer words weigh
more) over the sections, in Python: a personal set of starred notes is small
enough to read whole on every message. Swap in embeddings here if it ever
isn't good enough; the citation format doesn't change.

- search_text / read_text: the search_notes / read_note tools.
- context_for: run on every chat message; the best matching sections, if
  they match well, go into the message as data (the model cites them).
- save_note / append_note: actions, undoable from the app like the others.

Check how a note splits into sections:
    .venv\\Scripts\\python.exe bot_notes.py sections nota.md
"""
from __future__ import annotations

import math
import re
import sys
import unicodedata
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone

NOTE_COLUMNS = "id, title, body, starred, updated_at"
MAX_NOTES = 500            # starred notes read per search, newest first
SECTION_CHARS = 1500       # one section sent to the model, at most
NOTE_CHARS = 12000         # read_note, at most
SEARCH_LIMIT = 5
CONTEXT_LIMIT = 3          # sections attached to a message automatically

FRONT_MATTER = re.compile(r"^---[ \t]*\n[\s\S]*?\n---[ \t]*(?:\n|$)")
OPENER = re.compile(r"^(:{3,})\s*([A-Za-z][\w-]*)\s*(.*)$")
FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
HEADING = re.compile(r"^#{1,6}\s")


@dataclass
class Section:
    index: int
    heading: str
    text: str


def _fence_closes(line: str, fence: str) -> bool:
    t = line.strip()
    return t.startswith(fence) and not t.replace(fence[0], "")


def sections(body: str) -> list[Section]:
    """Same split as note_markdown.dart's parseNote."""
    text = FRONT_MATTER.sub("", (body or "").replace("\r\n", "\n"), count=1)
    lines = text.split("\n")
    out = [Section(0, "", "")]
    buf: list[str] = []
    fence: str | None = None
    i = 0
    while i < len(lines):
        line = lines[i]
        if fence:
            buf.append(line)
            if _fence_closes(line, fence):
                fence = None
        elif m := FENCE.match(line):
            fence = m[1]
            buf.append(line)
        elif HEADING.match(line):
            out[-1].text = "\n".join(buf).strip()
            buf = [line]
            out.append(Section(len(out), line.lstrip("#").strip(), ""))
        elif m := OPENER.match(line):
            # A ::: block goes in whole: headings inside it don't split.
            closer = re.compile(rf"^:{{{len(m[1])}}}\s*$")
            buf.append(line)
            inner: str | None = None
            i += 1
            while i < len(lines):
                ln = lines[i]
                buf.append(ln)
                if inner:
                    if _fence_closes(ln, inner):
                        inner = None
                elif closer.match(ln):
                    break
                elif f := FENCE.match(ln):
                    inner = f[1]
                i += 1
        else:
            buf.append(line)
        i += 1
    out[-1].text = "\n".join(buf).strip()
    return out


# --- Scoring ---

STOPWORDS = set("""
a o as os um uma uns umas de do da dos das em no na nos nas por pelo pela para pra com sem
que qual quais quando onde como quem porque porquê por que e ou mas se nao não sim ja já
eu tu ele ela nos nós voce você voces vocês meu minha meus minhas seu sua seus suas teu tua
isso isto aquilo esse essa este esta aquele aquela ao aos à às é era foi ser estar está
tem ter tenho tinha há me te lhe mim ti lá aqui ali sobre entre ate até mais menos muito
pouco algum alguma alguns nada tudo todo toda todos todas outro outra cada mesmo então
sabe saber lembra lembrar lembro diz dizer disse fala falar falei pode poder posso quero
fazer faz faço consegue coisa coisas nota notas anotei anotado anotação anotações estrela eu
the a an of to in on for with and or is are was what which who where when how my your
do does did can could please tell about know remember note notes
""".split())


def fold(text: str) -> str:
    text = unicodedata.normalize("NFKD", (text or "").lower())
    return "".join(c for c in text if not unicodedata.combining(c))


_STOP = {fold(w) for w in STOPWORDS}


def _stem(word: str) -> str:
    return word[:5] if len(word) > 5 else word.rstrip("s") or word


def _words(text: str) -> list[str]:
    """Words of the folded text; "wi-fi" also counts as "wifi"."""
    text = fold(text)
    return re.findall(r"\w+", text) + [m.replace("-", "") for m in re.findall(r"\w+(?:-\w+)+", text)]


def keywords(query: str) -> list[str]:
    seen, out = set(), []
    for w in _words(query):
        if (len(w) < 3 and not w.isdigit()) or w in _STOP:
            continue
        s = _stem(w)
        if s not in seen:
            seen.add(s)
            out.append(s)
    return out


def _stems(text: str) -> set[str]:
    return {_stem(w) for w in _words(text)}


@dataclass
class Hit:
    note: dict
    section: Section
    score: float
    matched: int     # distinct query keywords found

    @property
    def ref(self) -> str:
        return f"note:{self.note['id']}#s{self.section.index}"

    @property
    def label(self) -> str:
        title = (self.note.get("title") or "").strip() or "Sem título"
        return f"{title} › {self.section.heading}" if self.section.heading else title


def search(notes: list[dict], query: str, limit: int = SEARCH_LIMIT) -> list[Hit]:
    kws = keywords(query)
    if not kws:
        return []
    units = []
    for n in notes:
        title = _stems(n.get("title") or "")
        for s in sections(n.get("body") or ""):
            if s.text:
                units.append((n, s, title, _stems(s.text)))
    if not units:
        return []
    df = {k: sum(1 for *_, words in units if k in words) for k in kws}
    hits = []
    for n, s, title, words in units:
        found = [k for k in kws if k in words or k in title]
        if not found:
            continue
        score = sum(math.log(1 + len(units) / (1 + df[k])) + (0.5 if k in title else 0)
                    for k in found)
        hits.append(Hit(n, s, score, len(found)))
    hits.sort(key=lambda h: (h.matched, h.score), reverse=True)
    return hits[:limit]


def _excerpt(text: str) -> str:
    return text if len(text) <= SECTION_CHARS else text[:SECTION_CHARS] + "\n[... seção cortada]"


def hits_text(hits: list[Hit]) -> str:
    return "\n\n".join(f"[{h.label}]({h.ref})\n{_excerpt(h.section.text)}" for h in hits)


CITE = ("Ao usar uma informação destes trechos, cite a fonte logo depois dela com o link "
        "exatamente como está, por exemplo [Título › Seção](note:...#s1).")


# --- Supabase ---


async def fetch(sb, user_id: str, starred_only: bool = True) -> list[dict]:
    q = sb.table("notes").select(NOTE_COLUMNS).eq("user_id", user_id)
    if starred_only:
        q = q.eq("starred", True)
    res = await q.order("updated_at", desc=True).limit(MAX_NOTES).execute()
    return res.data


async def search_text(sb, user_id: str, query: str, scope: str = "starred") -> str:
    starred = scope != "all"
    hits = search(await fetch(sb, user_id, starred), query)
    if not hits:
        where = "nas notas com estrela" if starred else "nas notas"
        more = " Tente scope='all' para procurar em todas." if starred else ""
        return f"Nada encontrado {where} para {query!r}.{more}"
    return f"{len(hits)} trecho(s) das notas. {CITE}\n\n{hits_text(hits)}"


def _find(notes: list[dict], ref: str) -> dict | list[dict] | None:
    """A note by id, note: link, or (part of) its title; a list when ambiguous."""
    ref = (ref or "").strip()
    if m := re.search(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", ref):
        return next((n for n in notes if n["id"] == m[0]), None)
    key = fold(ref)
    exact = [n for n in notes if fold(n.get("title") or "").strip() == key]
    if exact:
        return exact[0]
    part = [n for n in notes if key and key in fold(n.get("title") or "")]
    return part[0] if len(part) == 1 else (part or None)


async def read_text(sb, user_id: str, ref: str) -> str:
    notes = await fetch(sb, user_id, starred_only=False)
    note = _find(notes, ref)
    if isinstance(note, list):
        return "Mais de uma nota com esse nome: " + "; ".join(
            f"{n.get('title') or 'Sem título'} (id={n['id']})" for n in note[:8])
    if not note:
        return f"Nota {ref!r} não encontrada. search_notes procura pelo conteúdo."
    parts = []
    for s in sections(note.get("body") or ""):
        if s.text:
            parts.append(f"(note:{note['id']}#s{s.index})\n{s.text}")
    text = "\n\n".join(parts) or "(vazia)"
    if len(text) > NOTE_CHARS:
        text = text[:NOTE_CHARS] + "\n[... nota cortada]"
    star = ", com estrela" if note.get("starred") else ""
    return (f"Nota \"{note.get('title') or 'Sem título'}\" (id={note['id']}{star}). "
            f"Cada seção começa com o link para citá-la. {CITE}\n\n{text}")


async def context_for(sb, user_id: str, message: str) -> str | None:
    """Starred-note sections that match the message well, as data for it."""
    kws = keywords(message)
    if not kws:
        return None
    hits = search(await fetch(sb, user_id), message, CONTEXT_LIMIT)
    need = max(1, math.ceil(len(kws) / 2))
    hits = [h for h in hits if h.matched >= need]
    if not hits:
        return None
    return ("Trechos das notas com estrela dele que podem ajudar (ignore se não tiverem "
            f"relação com a pergunta). {CITE}\n\n{hits_text(hits)}")


def _action(tool: str, summary: str, rows: list[dict], args: dict) -> dict:
    return {"id": uuid.uuid4().hex[:12], "tool": tool, "args": args,
            "summary": summary, "status": "done", "rows": rows}


async def save_note(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    title = str(args.get("title") or "").strip()
    body = str(args.get("content") or "").strip()
    if not body:
        return "Nada salvo: a nota ficou vazia.", None
    starred = bool(args.get("starred"))
    res = await sb.table("notes").insert({"user_id": user_id, "title": title, "body": body,
                                          "starred": starred}).execute()
    row = res.data[0]
    summary = f"Nota: {title or body.splitlines()[0][:60]}" + (" ★" if starred else "")
    return (f"Feito: {summary}. Link: [{title or 'nota'}](note:{row['id']}#s0)",
            _action("save_note", summary, [{"table": "notes", "id": row["id"]}],
                    {"title": title, "starred": starred}))


async def append_note(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    content = str(args.get("content") or "").strip()
    if not content:
        return "Nada feito: faltou o texto.", None
    notes = await fetch(sb, user_id, starred_only=False)
    note = _find(notes, str(args.get("note") or ""))
    if isinstance(note, list):
        return ("Mais de uma nota com esse nome, pergunte qual: " +
                "; ".join(n.get("title") or "Sem título" for n in note[:8])), None
    if not note:
        return "Não achei essa nota. Pergunte o nome ou use save_note para criar.", None
    old = note.get("body") or ""
    body = (old.rstrip() + "\n\n" + content) if old.strip() else content
    await sb.table("notes").update({
        "body": body, "updated_at": datetime.now(timezone.utc).isoformat(),
    }).eq("id", note["id"]).execute()
    title = note.get("title") or "Sem título"
    summary = f"Acrescentado à nota {title}"
    index = len(sections(body)) - 1
    return (f"Feito: {summary}. Link: [{title}](note:{note['id']}#s{index})",
            _action("append_note", summary,
                    [{"table": "notes", "id": note["id"],
                      "restore": {"body": old, "updated_at": note.get("updated_at")}}],
                    {"note": title}))


def main() -> None:
    if len(sys.argv) >= 3 and sys.argv[1] == "sections":
        for s in sections(open(sys.argv[2], encoding="utf-8").read()):
            print(f"--- s{s.index} {s.heading!r}\n{s.text}\n")
        return
    print(__doc__)


if __name__ == "__main__":
    main()
