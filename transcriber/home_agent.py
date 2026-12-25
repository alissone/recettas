"""Voice notes recorded on the Casa list (voice_notes.target = 'home',
migration 065): everything said becomes home_items, sorted by kind, room
and category, minus what is already on the list.

The worker calls run() in place of agent.plan/execute and stores the
returned action in voice_notes.agent_actions, so the app's notice and its
"Desfazer" work as for any other note (agent.undo deletes the rows).

Dry run, no database (a fake current list with --lista):
    .venv\\Scripts\\python.exe home_agent.py "na cozinha tem que trocar a torneira" --lista "Pintar a sala"
"""
from __future__ import annotations

import argparse
import asyncio
import json
import re
import unicodedata
import uuid
from pathlib import Path

PROMPT = (Path(__file__).resolve().parent / "home_prompt.md").read_text(encoding="utf-8")
TABLE = "home_items"
TOOL = "add_home_items"
KINDS = ("fazer", "achar", "guardar")
WHOLE_HOUSE = "Casa toda"
# Same defaults as lib/models/home_item.dart.
ROOMS = ["Cozinha", "Sala", "Quarto", "Banheiro", "Lavanderia", "Escritório", "Garagem",
         "Quintal", WHOLE_HOUSE]
CATEGORIES = ["Elétrica", "Encanamento", "Comida", "Limpeza", "Organização", "Conserto",
              "Pintura", "Móveis", "Jardim", "Outros"]
MAX_KNOWN = 300  # open items shown to the model, newest first

SCHEMA = {
    "type": "object",
    "properties": {
        "itens": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "titulo": {"type": "string"},
                    "tipo": {"type": "string", "enum": list(KINDS)},
                    "comodos": {"type": "array", "items": {"type": "string"}},
                    "categoria": {"type": "string"},
                    "ja_anotado": {"type": ["integer", "null"]},
                },
                "required": ["titulo", "tipo", "comodos", "categoria", "ja_anotado"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["itens"],
    "additionalProperties": False,
}


def key(text: str) -> str:
    """Case, accents, punctuation and spacing ignored."""
    text = unicodedata.normalize("NFKD", text.lower())
    text = "".join(c for c in text if not unicodedata.combining(c))
    return " ".join(re.findall(r"\w+", text))


def _names(defaults: list[str], used) -> list[str]:
    """The defaults plus the names in use, one spelling of each."""
    out = {key(n): n for n in defaults}
    for name in used:
        if name and key(name):
            out.setdefault(key(name), name)
    return list(out.values())


def _same(a: dict, b: dict) -> bool:
    """Literally the same item (the model judges the reworded ones)."""
    return (a["kind"] == b["kind"] and key(a["title"]) == key(b["title"])
            and {key(r) for r in a["rooms"]} == {key(r) for r in b["rooms"]})


def message(transcript: str, known: list[dict], rooms: list[str], categories: list[str]) -> str:
    lines = [f"{i}. [{k['kind']}] {k['title']}"
             + (f" ({', '.join(k['rooms'])})" if k["rooms"] else "")
             for i, k in enumerate(known, 1)]
    return (f"Cômodos: {', '.join(rooms)}\n"
            f"Categorias: {', '.join(categories)}\n\n"
            f"Lista atual (o que já está anotado):\n" + ("\n".join(lines) or "(vazia)")
            + f"\n\nTranscrição:\n\n{transcript}")


def parse(text: str, known: list[dict], rooms: list[str], categories: list[str]
          ) -> tuple[list[dict], list[str]]:
    """The model's JSON -> (new items, titles that were already on the list)."""
    room_names = {key(r): r for r in rooms}
    cat_names = {key(c): c for c in categories}
    new: list[dict] = []
    repeated: list[str] = []
    for it in json.loads(text)["itens"]:
        title = str(it.get("titulo") or "").strip()
        if not title:
            continue
        item_rooms: list[str] = []
        for r in it.get("comodos") or []:
            r = str(r).strip()
            if not key(r):
                continue
            # A room said for the first time gets one spelling for this note.
            name = room_names.setdefault(key(r), r[:1].upper() + r[1:])
            if name not in item_rooms:
                item_rooms.append(name)
        if WHOLE_HOUSE in item_rooms:
            item_rooms = [WHOLE_HOUSE]
        cat = str(it.get("categoria") or "").strip()
        item = {
            "title": title[:1].upper() + title[1:],
            "kind": it.get("tipo") if it.get("tipo") in KINDS else "fazer",
            "rooms": item_rooms,
            "category": cat_names.setdefault(key(cat), cat[:1].upper() + cat[1:])
            if key(cat) else "Outros",
        }
        n = it.get("ja_anotado")
        if isinstance(n, int) and 1 <= n <= len(known):
            repeated.append(known[n - 1]["title"])
        elif any(_same(item, k) for k in known):
            repeated.append(item["title"])
        elif not any(_same(item, k) for k in new):
            new.append(item)
    return new, list(dict.fromkeys(repeated))


def summary(new: list[dict], repeated: list[str]) -> str:
    if not new and not repeated:
        return "Casa: não achei nada para anotar no áudio"
    parts = []
    if new:
        shown = ", ".join(i["title"] for i in new[:4])
        more = f" +{len(new) - 4}" if len(new) > 4 else ""
        parts.append(f"{len(new)} {'novo' if len(new) == 1 else 'novos'} ({shown}{more})")
    if repeated:
        parts.append(f"{len(repeated)} já {'estava' if len(repeated) == 1 else 'estavam'} na lista")
    return "Casa: " + "; ".join(parts)


def plan(llm, transcript: str, known: list[dict], max_tokens: int = 8000
         ) -> tuple[list[dict], list[str]]:
    """Blocking: one model call."""
    rooms = _names(ROOMS, (r for k in known for r in k["rooms"]))
    categories = _names(CATEGORIES, (k.get("category") for k in known))
    reply = llm.complete(
        [{"role": "system", "content": PROMPT
          + "\n\nResponda só com um JSON que siga este schema:\n"
          + json.dumps(SCHEMA, ensure_ascii=False)},
         {"role": "user", "content": message(transcript, known, rooms, categories)}],
        response_format={"type": "json_schema", "json_schema": {
            "name": "output", "schema": SCHEMA, "strict": True}},
        max_tokens=max_tokens)
    if not reply.content.strip():
        raise RuntimeError("o modelo respondeu vazio")
    return parse(reply.content, known, rooms, categories)


async def run(sb, note: dict, llm) -> list[dict]:
    """Adds what is new in the note to home_items; returns agent_actions."""
    # A rerun ("Refazer", or a run that died halfway) replaces what this
    # note had added, except what was already ticked or removed.
    await (sb.table(TABLE).delete().eq("voice_note_id", note["id"])
           .is_("done_at", "null").is_("archived_at", "null").execute())
    known = (await sb.table(TABLE).select("title, kind, rooms, category")
             .eq("user_id", note["user_id"]).is_("done_at", "null").is_("archived_at", "null")
             .order("created_at", desc=True).limit(MAX_KNOWN).execute()).data
    new, repeated = await asyncio.to_thread(plan, llm, note.get("transcript") or "", known)
    rows = []
    if new:
        res = await sb.table(TABLE).insert([
            {**it, "user_id": note["user_id"], "voice_note_id": note["id"]} for it in new
        ]).execute()
        rows = [{"table": TABLE, "id": r["id"]} for r in res.data]
    return [{
        "id": uuid.uuid4().hex[:12], "tool": TOOL,
        "args": {"items": new, "repeated": repeated},
        "summary": summary(new, repeated), "confidence": 1.0, "reason": None,
        "status": "done", "rows": rows,
    }]


def main() -> None:
    from agent import AGENT_MODEL, ModelServer
    ap = argparse.ArgumentParser(description="Dry run: what a home note would add.")
    ap.add_argument("text")
    ap.add_argument("--lista", action="append", default=[], help="item already on the list")
    ap.add_argument("--model", default=AGENT_MODEL)
    a = ap.parse_args()
    known = [{"title": t, "kind": "fazer", "rooms": [], "category": None} for t in a.lista]
    server = ModelServer(a.model)
    try:
        new, repeated = plan(server.start(), a.text, known)
    finally:
        server.stop()
    print(summary(new, repeated))
    for it in new:
        print(f"  [{it['kind']}] {it['title']} | {', '.join(it['rooms']) or '-'} | {it['category']}")


if __name__ == "__main__":
    main()
