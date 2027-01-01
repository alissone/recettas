"""Transcribe voice notes recorded in the Recettas app, and summarize them on request.

Runs on the PC that has WhisperX. Everything is outbound: the worker
subscribes to Supabase Realtime changes on public.voice_notes (so new
notes are picked up within a second or two) and also polls every
POLL_SECONDS in case the realtime socket drops. No inbound port, no
Tailscale - it works from any network that can reach Supabase.

For each queued note: download the audio from the "voice-notes" bucket,
run WhisperX (transcribe_one.bat), write the transcript to the row and
delete the audio. Claude tasks are requested by setting a status column
to 'requested': summary_status (action-item bullets -> summary),
shopping_status (things to buy -> shopping), expenses_status (spoken
purchases -> rows in purchases, echoed in expenses) and pantry_status
(ingredients at home -> rows in pantry_items, echoed in pantry; read by
the /receitas Claude command, see scripts/receitas).

Each note carries the language picked on the recorder (pt/en), used for
WhisperX. Right after transcribing, the local assistant (agent.py, a small
LLM from C:\\dev\\locallama) may act on the note by itself: Gastos, Compras,
Afazeres, events, Sono. agent_status: 'requested' runs it, 'apply' carries
out what the app confirmed or asked to undo. If the local model is down the
note just keeps its transcript (agent_status = 'error'). Notes recorded on
the Casa list (target = 'home', migration 065) go to home_agent.py instead:
what was said becomes home_items, minus what is already there.

Model: every LLM task here (chat, the voice-note assistant, the note
buttons, recruiter replies) uses the model picked in the app's assistant
chat (profiles.assistant_model, migration 050): Claude via the API
(claude_llm.py) or a local one, kept loaded for BOT_IDLE_SECONDS and
unloaded before WhisperX. Default and fallback: BOT_MODEL (9B).

Bot chats (Chat tab -> robot button, migrations/047): user messages in
bot_messages with status 'requested' are answered by the same local model
(bot_chat.py), which then stays loaded for BOT_IDLE_SECONDS so a
conversation flows; it is unloaded before any transcription.
"""
import time
import asyncio
import json
import os
import re
import subprocess
import sys
import tempfile
import uuid
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import anthropic
from dotenv import load_dotenv
from realtime.types import RealtimePostgresChangesListenEvent
from supabase import AsyncClient, acreate_client

SCRIPT_DIR = Path(__file__).resolve().parent
load_dotenv(SCRIPT_DIR / ".env")

SUPABASE_URL = os.environ.get("SUPABASE_URL") or "https://jixjuabvprbyupmaqtma.supabase.co"
SUPABASE_KEY = os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "")
CLAUDE_MODEL = os.environ.get("CLAUDE_MODEL") or "claude-opus-5-5"
WHISPER_MODEL = os.environ.get("WHISPER_MODEL") or "large-v2"
WHISPER_LANGUAGE = os.environ.get("WHISPER_LANGUAGE") or "pt"
POLL_SECONDS = int(os.environ.get("POLL_SECONDS") or 60)
AGENT_ENABLED = (os.environ.get("AGENT_ENABLED") or "1") not in ("0", "false", "no")

try:
    import agent
    from locallm import LocalLLM, LocalLLMError
except Exception as _e:  # noqa: BLE001 - the worker still transcribes without it
    print(f"Assistente local indisponível: {_e}", flush=True)
    agent = None
    AGENT_ENABLED = False

try:
    import home_agent  # recordings made on the Casa list (migration 065)
except Exception as _e:  # noqa: BLE001 - those notes report the error instead
    print(f"Lista da casa indisponível: {_e}", flush=True)
    home_agent = None

try:
    import bot_chat
    import bot_data
    import bot_files
    import bot_health
    import bot_notes
    import briefing
    import bot_tools
except Exception as _e:  # noqa: BLE001
    print(f"Chat com o assistente indisponível: {_e}", flush=True)
    bot_chat = None

try:
    from claude_llm import ClaudeLLM
except Exception as _e:  # noqa: BLE001 - local models still work
    print(f"Claude indisponível: {_e}", flush=True)
    ClaudeLLM = None

try:
    import full_review  # "Análise completa" in the assistant chat
except Exception as _e:  # noqa: BLE001
    print(f"Análise completa indisponível: {_e}", flush=True)
    full_review = None

try:
    # Previsão de compras (Compras > Previsão no app, migration 053).
    sys.path.insert(0, str(SCRIPT_DIR.parent / "scripts"))
    import previsao_compras
except Exception as _e:  # noqa: BLE001
    print(f"Previsão de compras indisponível: {_e}", flush=True)
    previsao_compras = None

try:
    # Standard purchase names (assets/purchase_names.json), for receipt items.
    sys.path.insert(0, str(SCRIPT_DIR.parent / "scripts"))
    from purchase_names import normalize as standard_name
except Exception as _e:  # noqa: BLE001 - receipts keep the names as read
    print(f"Nomes padronizados indisponíveis: {_e}", flush=True)
    standard_name = None

import code_chat  # Claude Code from the app (migration 062)

try:
    import speech  # Parakeet + Kokoro for voice messages in the chat
except Exception as _e:  # noqa: BLE001 - text chat still works
    print(f"Voz no chat indisponível: {_e}", flush=True)
    speech = None

BOT_TABLE = "bot_messages"
FORECAST_TABLE = "shopping_forecasts"
# Local model that groups item names for the forecast (only new names go to
# it; the rest come from scripts/previsao_compras_grupos.json).
FORECAST_MODEL = os.environ.get("FORECAST_MODEL") or "qwen4-35b-a3b"
BUCKET = "voice-notes"
TABLE = "voice_notes"
TRANSCRIBE_BAT = SCRIPT_DIR / "transcribe_one.bat"
SUMMARY_PROMPT = (SCRIPT_DIR / "summary_prompt.md").read_text(encoding="utf-8")
SHOPPING_PROMPT = (SCRIPT_DIR / "shopping_prompt.md").read_text(encoding="utf-8")
EXPENSES_PROMPT = (SCRIPT_DIR / "expenses_prompt.md").read_text(encoding="utf-8")
# Structured output for "Lançar gastos"; field meanings are in expenses_prompt.md.
EXPENSES_SCHEMA = {
    "type": "object",
    "properties": {
        "itens": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "item": {"type": "string"},
                    "valor": {"type": "number"},
                    "local": {"type": ["string", "null"]},
                    "data": {"type": ["string", "null"]},
                    "categoria": {"type": ["string", "null"]},
                },
                "required": ["item", "valor", "local", "data", "categoria"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["itens"],
    "additionalProperties": False,
}
PANTRY_PROMPT = (SCRIPT_DIR / "pantry_prompt.md").read_text(encoding="utf-8")
# Structured output for "Guardar o que há na cozinha" (see pantry_prompt.md).
PANTRY_SCHEMA = {
    "type": "object",
    "properties": {
        "itens": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "nome": {"type": "string"},
                    "quantidade": {"type": ["string", "null"]},
                },
                "required": ["nome", "quantidade"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["itens"],
    "additionalProperties": False,
}
# "Responder recrutador" (Mais tab): rows in job_replies, see
# migrations/045_job_replies.sql. The profile is re-read on every request
# so edits apply without restarting the worker.
JOB_TABLE = "job_replies"
JOB_REPLY_PROMPT = (SCRIPT_DIR / "job_reply_prompt.md").read_text(encoding="utf-8")
JOB_REPLY_PROFILE = SCRIPT_DIR / "job_reply_profile.md"
JOB_REPLY_SCHEMA = {
    "type": "object",
    "properties": {
        "assunto": {"type": ["string", "null"]},
        "resposta": {"type": "string"},
        "notas": {"type": "string"},
    },
    "required": ["assunto", "resposta", "notas"],
    "additionalProperties": False,
}
# TIL cards (Mais > TIL, migration 056): translation + optional context
# note. Local Qwen by default (the user asked for it); row model 'claude'
# goes through the API.
TIL_TABLE = "til_cards"
TIL_MODEL = os.environ.get("TIL_MODEL") or "qwen4-35b-a3b"
TIL_PROMPT = (SCRIPT_DIR / "til_prompt.md").read_text(encoding="utf-8")
TIL_SCHEMA = {
    "type": "object",
    "properties": {
        "traducao": {"type": "string"},
        "idioma_original": {"type": "string"},
        "nota": {"type": ["string", "null"]},
    },
    "required": ["traducao", "idioma_original", "nota"],
    "additionalProperties": False,
}
TIL_LANGS = {"pt": "português do Brasil", "en": "inglês", "es": "espanhol"}
# Receipt photos (Compras > Fila de cupons, migration 058): read by a local
# vision model (Qwen4 35B-A3B has one; Gemma wasn't good enough) and turned
# into purchases.
RECEIPT_TABLE = "receipt_jobs"
RECEIPT_BUCKET = "receipts"
RECEIPT_MODEL = os.environ.get("RECEIPT_MODEL") or "qwen4-35b-a3b"
RECEIPT_PROMPT = (SCRIPT_DIR / "receipt_prompt.md").read_text(encoding="utf-8")
RECEIPT_SCHEMA = {
    "type": "object",
    "properties": {
        "estabelecimento": {"type": "string"},
        "data": {"type": "string"},
        "total": {"type": ["number", "null"]},
        "itens": {"type": "array", "items": {
            "type": "object",
            "properties": {
                "nome": {"type": "string"},
                "quantidade": {"type": "number"},
                "valor_unitario": {"type": "number"},
                "valor_total": {"type": "number"},
            },
            "required": ["nome", "quantidade", "valor_unitario", "valor_total"],
            "additionalProperties": False,
        }},
    },
    "required": ["estabelecimento", "data", "total", "itens"],
    "additionalProperties": False,
}
WEEKDAYS_PT = ["segunda-feira", "terça-feira", "quarta-feira", "quinta-feira",
               "sexta-feira", "sábado", "domingo"]
# Models that accept the server-side refusal fallback ("default" routing).
ERROR_TAIL_CHARS = 500
MIN_AUDIO_BYTES = 1024


def log(msg: str) -> None:
    print(f"[{datetime.now():%H:%M:%S}] {msg}", flush=True)


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


# --- Transcription ---


try:
    # The PC-wide GPU lock (C:\dev\locallama\gpulock.py, on the path via agent.py): WhisperX
    # waits for a local model to step aside, and the llmq queue steps aside between two requests.
    from gpulock import gpu_lock
except Exception:  # noqa: BLE001 - without it WhisperX just runs
    from contextlib import nullcontext

    def gpu_lock(label: str):
        return nullcontext()


def run_whisperx(audio: Path, out_dir: Path, language: str) -> str:
    """Run WhisperX on audio (blocking); return the transcript text."""
    with gpu_lock(f"Recettas WhisperX: {audio.name}"):
        proc = subprocess.run(
            ["cmd.exe", "/c", str(TRANSCRIBE_BAT), str(audio), str(out_dir),
             WHISPER_MODEL, language],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
    output = proc.stdout.decode("utf-8", errors="replace")
    if proc.returncode != 0:
        raise RuntimeError(f"WhisperX falhou ({proc.returncode}): {output[-ERROR_TAIL_CHARS:]}")
    txt = out_dir / f"{audio.stem}.txt"
    if not txt.exists():
        raise RuntimeError(f"WhisperX não gerou {txt.name}: {output[-ERROR_TAIL_CHARS:]}")
    return txt.read_text(encoding="utf-8").strip()


async def claim(sb: AsyncClient, note_id: str, column: str, from_status: str) -> bool:
    """Atomically move a note from from_status to 'processing'; False if someone beat us."""
    res = await (
        sb.table(TABLE)
        .update({column: "processing", "updated_at": now_iso()})
        .eq("id", note_id)
        .eq(column, from_status)
        .execute()
    )
    return bool(res.data)


async def transcribe_note(sb: AsyncClient, note: dict) -> None:
    note_id = note["id"]
    if not await claim(sb, note_id, "status", "queued"):
        return
    audio_path = note["audio_path"]
    language = note.get("language") or WHISPER_LANGUAGE
    log(f"Transcrevendo {note_id} ({note.get('duration_seconds') or '?'}s, {language})...")
    try:
        audio = await sb.storage.from_(BUCKET).download(audio_path)
        if len(audio) < MIN_AUDIO_BYTES:
            # e.g. an m4a with only its header: the phone's recorder never
            # captured audio. ffmpeg's "Invalid data" would hide that.
            raise RuntimeError(
                f"Áudio vazio ({len(audio)} bytes) - a gravação falhou no celular")
        with tempfile.TemporaryDirectory(prefix="voice_note_") as tmp:
            tmp_dir = Path(tmp)
            local = tmp_dir / f"{note_id}{Path(audio_path).suffix or '.m4a'}"
            local.write_bytes(audio)
            # WhisperX blocks for minutes; keep the event loop (and the
            # realtime heartbeat) alive meanwhile.
            transcript = await asyncio.to_thread(run_whisperx, local, tmp_dir, language)
        # Save the text before deleting the audio, so a failure in
        # between never loses the recording.
        await sb.table(TABLE).update({
            "status": "done",
            "transcript": transcript,
            "error_message": None,
            "audio_path": None,
            # The local assistant looks at every new transcript.
            **({"agent_status": "requested"} if AGENT_ENABLED and transcript else {}),
            "updated_at": now_iso(),
        }).eq("id", note_id).execute()
        try:
            await sb.storage.from_(BUCKET).remove([audio_path])
        except Exception as e:  # noqa: BLE001 - orphaned audio is harmless
            log(f"Aviso: não consegui apagar {audio_path}: {e}")
        log(f"Pronto {note_id}: {len(transcript)} caracteres")
    except Exception as e:  # noqa: BLE001 - any failure is reported on the row
        log(f"Erro em {note_id}: {e}")
        await sb.table(TABLE).update({
            "status": "error",
            "error_message": str(e)[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", note_id).execute()


# --- Claude tasks (summary, shopping list, expenses) ---


async def ask(sb: AsyncClient, user_id: str, system: str, content: str,
              effort: str = "low", json_schema: dict | None = None) -> str:
    """One request to the user's assistant model (Modelo do assistente in
    the app: Claude or a local one); returns the response text."""
    global _bot_last_used
    llm, name = await assistant_llm(await assistant_model(sb, user_id), effort)
    fmt = None
    if json_schema:
        fmt = {"type": "json_schema", "json_schema": {"name": "output", "schema": json_schema,
                                                      "strict": True}}
        # The prompts describe the fields but not the wrapper; without this
        # the local models, held to the schema, tend to close {"itens": []}.
        system += ("\n\nResponda só com um JSON que siga este schema:\n"
                   + json.dumps(json_schema, ensure_ascii=False))
    try:
        reply = await asyncio.to_thread(
            llm.complete, [{"role": "system", "content": system},
                           {"role": "user", "content": content}],
            response_format=fmt, max_tokens=bot_chat.BOT_MAX_TOKENS * 2)
    except LocalLLMError as e:
        raise RuntimeError(f"{name} não respondeu: {e}") from e
    finally:
        _bot_last_used = time.monotonic()
    text = reply.content.strip()
    if not text:
        raise RuntimeError(f"{name} respondeu vazio")
    return text


def transcript_message(note: dict) -> str:
    return f"Transcrição:\n\n{note.get('transcript') or ''}"


async def summary_work(sb: AsyncClient, client: anthropic.Anthropic, note: dict) -> dict:
    text = await ask(sb, note["user_id"], SUMMARY_PROMPT, transcript_message(note))
    return {"summary": text}


async def shopping_work(sb: AsyncClient, client: anthropic.Anthropic, note: dict) -> dict:
    text = await ask(sb, note["user_id"], SHOPPING_PROMPT, transcript_message(note))
    return {"shopping": text}


def parse_date(value) -> date | None:
    try:
        return date.fromisoformat(str(value)) if value else None
    except ValueError:
        return None


class TaskCancelled(Exception):
    """The app cancelled the task (status column reset) while it ran."""


async def still_claimed(sb: AsyncClient, note_id: str, status_column: str) -> bool:
    res = await sb.table(TABLE).select("id").eq("id", note_id).eq(
        status_column, "processing").execute()
    return bool(res.data)


async def target_list(sb: AsyncClient, user_id: str) -> str:
    """Owner id of the Gastos list to insert into.

    A shared list the user was invited to (migrations 012/013) wins over
    their own: that's the list they actually keep. With several, the one
    with the most recent purchase.
    """
    invites = await (
        sb.table("list_invites").select("inviter_id")
        .eq("invitee_id", user_id).eq("status", "accepted").execute()
    )
    shared = [r["inviter_id"] for r in invites.data]
    if len(shared) <= 1:
        return shared[0] if shared else user_id
    latest = await (
        sb.table("purchases").select("user_id").in_("user_id", shared)
        .order("created_at", desc=True).limit(1).execute()
    )
    return latest.data[0]["user_id"] if latest.data else shared[0]


async def expenses_work(sb: AsyncClient, client: anthropic.Anthropic, note: dict) -> dict:
    """Extract spoken purchases and insert them into Gastos (purchases)."""
    note_id = note["id"]
    # The phone's day, as far as this PC can tell (both are in Brazil).
    recorded = datetime.fromisoformat(note["recorded_at"]).astimezone().date()
    # Categories belong to the list, so use the target list's own.
    owner_id = await target_list(sb, note["user_id"])
    cats = await (
        sb.table("purchase_categories").select("id, name")
        .eq("user_id", owner_id).execute()
    )
    cat_ids = {c["name"].casefold(): c["id"] for c in cats.data}
    context = (
        f"Data da gravação: {recorded.isoformat()} ({WEEKDAYS_PT[recorded.weekday()]})\n"
        f"Categorias: {', '.join(c['name'] for c in cats.data) or '(nenhuma)'}\n\n"
        + transcript_message(note)
    )
    text = await ask(sb, note["user_id"], EXPENSES_PROMPT, context, "medium", EXPENSES_SCHEMA)
    items = []
    for it in json.loads(text)["itens"]:
        valor = round(float(it.get("valor") or 0), 2)
        name = (it.get("item") or "").strip()
        if valor <= 0 or not name:
            continue
        categoria = it.get("categoria")
        items.append({
            "item": name,
            "valor": valor,
            "local": (it.get("local") or "").strip() or None,
            "data": (parse_date(it.get("data")) or recorded).isoformat(),
            "categoria": categoria if categoria and categoria.casefold() in cat_ids else None,
        })
    # Cancelled while Claude was thinking: don't touch Gastos.
    if not await still_claimed(sb, note_id, "expenses_status"):
        raise TaskCancelled
    # Replace whatever an earlier run for this note inserted ("Refazer", or
    # a run that died before marking the note done).
    await sb.table("purchases").delete().eq("voice_note_id", note_id).execute()
    if items:
        await sb.table("purchases").insert([{
            "user_id": owner_id,
            "purchase_date": it["data"],
            "item": it["item"],
            "valor": it["valor"],
            "local": it["local"],
            "category_id": cat_ids.get(it["categoria"].casefold()) if it["categoria"] else None,
            "voice_note_id": note_id,
        } for it in items]).execute()
    return {"expenses": items}


async def pantry_work(sb: AsyncClient, client: anthropic.Anthropic, note: dict) -> dict:
    """Save the ingredients said in the note as that day's pantry."""
    note_id = note["id"]
    recorded = datetime.fromisoformat(note["recorded_at"]).astimezone().date()
    text = await ask(sb, note["user_id"], PANTRY_PROMPT, transcript_message(note), "low",
                     PANTRY_SCHEMA)
    items, seen = [], set()
    for it in json.loads(text)["itens"]:
        name = (it.get("nome") or "").strip()
        if not name or name.casefold() in seen:
            continue
        seen.add(name.casefold())
        items.append({"nome": name, "quantidade": (it.get("quantidade") or "").strip() or None})
    if not await still_claimed(sb, note_id, "pantry_status"):
        raise TaskCancelled
    # Replace what an earlier run for this note saved ("Refazer").
    await sb.table("pantry_items").delete().eq("voice_note_id", note_id).execute()
    if items:
        await sb.table("pantry_items").insert([{
            "user_id": note["user_id"],
            "voice_note_id": note_id,
            "name": it["nome"],
            "quantity": it["quantidade"],
            "seen_on": recorded.isoformat(),
        } for it in items]).execute()
    return {"pantry": items}


# status column -> (log label, work)
TASKS = {
    "summary_status": ("Resumindo", summary_work),
    "shopping_status": ("Lista de compras de", shopping_work),
    "expenses_status": ("Lançando gastos de", expenses_work),
    "pantry_status": ("Guardando a cozinha de", pantry_work),
}


def api_error_message(e: Exception) -> str:
    """Readable message for the app, for any failure of a Claude task."""
    if isinstance(e, anthropic.AuthenticationError):
        return "ANTHROPIC_API_KEY inválida no .env do transcriber"
    if isinstance(e, anthropic.RateLimitError):
        return f"Limite de uso da API: {e}"
    if isinstance(e, anthropic.APIStatusError):
        return f"Erro da API ({e.status_code}): {e.message}"
    if isinstance(e, anthropic.APIConnectionError):
        return "Sem conexão com a API da Anthropic"
    return str(e)


# --- Local assistant (agent.py) ---

async def run_agents(sb: AsyncClient, notes: list[dict]) -> None:
    """Run the assistant on a batch of notes with each user's assistant model
    (the one picked in the app's assistant chat). A local model stays loaded
    for BOT_IDLE_SECONDS like the chat's, and is unloaded before WhisperX
    (both happen in this one loop, one after the other)."""
    global _bot_last_used
    for note in notes:
        llm = name = None
        if note["agent_status"] == "requested":
            try:
                llm, name = await assistant_llm(
                    await assistant_model(sb, note["user_id"]), effort="medium")
            except Exception as e:  # noqa: BLE001 - reported on the note below
                name = str(e)
        await run_agent(sb, note, llm, name)
        _bot_last_used = time.monotonic()


async def run_agent(sb: AsyncClient, note: dict, llm, model: str | None = None) -> None:
    """Plan and run actions for a note ('requested'), or apply what the app
    confirmed / asked to undo ('apply')."""
    note_id, mode = note["id"], note["agent_status"]
    if not await claim(sb, note_id, "agent_status", mode):
        return
    try:
        recorded = datetime.fromisoformat(note["recorded_at"]).astimezone()
        owner_id = await target_list(sb, note["user_id"])
        cats = await (
            sb.table("purchase_categories").select("id, name")
            .eq("user_id", owner_id).execute()
        )
        cat_ids = {c["name"].casefold(): c["id"] for c in cats.data}
        actions = note.get("agent_actions") or []
        if mode == "requested":
            # A rerun replaces whatever the previous run did.
            for a in actions:
                if a.get("status") == "done":
                    await agent.undo(sb, a)
            if llm is None:
                raise RuntimeError(f"Modelo do assistente não subiu: {model}")
            log(f"Assistente lendo {note_id} ({model})...")
            try:
                if note.get("target") == "home":
                    # Recorded on the Casa list: only home items, never todos.
                    if home_agent is None:
                        raise RuntimeError("Lista da casa indisponível no PC")
                    actions = await home_agent.run(sb, note, llm)
                else:
                    result = await asyncio.to_thread(
                        agent.plan, llm, note.get("transcript") or "", recorded,
                        note.get("language") or WHISPER_LANGUAGE, [c["name"] for c in cats.data])
                    actions = result.actions
            except LocalLLMError as e:
                raise RuntimeError(f"Modelo ({model}) não respondeu: {e}") from e
        for a in actions:
            if a.get("status") == "confirmed":
                try:
                    a["rows"] = await agent.execute(sb, a, note, owner_id, cat_ids)
                    a["status"] = "done"
                except Exception as e:  # noqa: BLE001 - reported on the action
                    a["status"], a["error"] = "error", str(e)[:300]
            elif a.get("status") == "undo":
                await agent.undo(sb, a)
                a["status"] = "undone"
        await sb.table(TABLE).update({
            "agent_status": "done",
            "agent_actions": actions,
            # The app shows a snackbar/dialog for a new run; for 'apply' it
            # was the app that asked, so it already knows.
            "agent_notified": mode == "apply" or not actions,
            "updated_at": now_iso(),
        }).eq("id", note_id).eq("agent_status", "processing").execute()
        log(f"Assistente {note_id}: " + (
            "; ".join(f"{a['status']}: {a['summary']}" for a in actions) or "nenhuma ação"))
    except Exception as e:  # noqa: BLE001 - reported on the row
        log(f"Erro (assistente) {note_id}: {e}")
        await sb.table(TABLE).update({
            "agent_status": "error",
            "error_message": str(e)[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", note_id).eq("agent_status", "processing").execute()


# --- Recruiter replies (job_replies) ---


def job_reply_message(row: dict) -> str:
    channel = "e-mail" if row.get("channel") == "email" else "mensagem do LinkedIn"
    parts = [
        f"<perfil>\n{JOB_REPLY_PROFILE.read_text(encoding='utf-8')}\n</perfil>",
        f"Hoje é {date.today().isoformat()}. Canal: {channel}.",
        f"Mensagem recebida:\n\n{row['message']}",
    ]
    if row.get("job_description"):
        parts.append(f"Descrição da vaga:\n\n{row['job_description']}")
    parts.append(f"Instruções do Alisson: {row.get('instructions') or '(nenhuma)'}")
    return "\n\n---\n\n".join(parts)


async def job_reply_task(sb: AsyncClient, client: anthropic.Anthropic, row: dict) -> None:
    row_id = row["id"]
    claimed = await (
        sb.table(JOB_TABLE).update({"status": "processing", "updated_at": now_iso()})
        .eq("id", row_id).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    log(f"Respondendo recrutador {row_id}...")
    try:
        text = await ask(sb, row["user_id"], JOB_REPLY_PROMPT, job_reply_message(row),
                         "medium", JOB_REPLY_SCHEMA)
        out = json.loads(text)
        # Only if still ours: "Cancelar" in the app moves it to 'error'.
        res = await sb.table(JOB_TABLE).update({
            "status": "done",
            "subject": (out.get("assunto") or "").strip() or None,
            "reply": out["resposta"].strip(),
            "notes": (out.get("notas") or "").strip() or None,
            "error_message": None,
            "updated_at": now_iso(),
        }).eq("id", row_id).eq("status", "processing").execute()
        log(f"Pronto: resposta {row_id}" if res.data else f"Cancelado no app: resposta {row_id}")
    except Exception as e:  # noqa: BLE001 - reported on the row
        message = api_error_message(e)
        log(f"Erro (resposta) {row_id}: {message}")
        await sb.table(JOB_TABLE).update({
            "status": "error",
            "error_message": message[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", row_id).eq("status", "processing").execute()


async def run_task(sb: AsyncClient, client: anthropic.Anthropic, status_column: str,
                   note: dict) -> None:
    note_id = note["id"]
    if not await claim(sb, note_id, status_column, "requested"):
        return
    label, work = TASKS[status_column]
    log(f"{label} {note_id}...")
    try:
        fields = await work(sb, client, note)
        # Only if still ours: "Cancelar" in the app resets the column.
        res = await sb.table(TABLE).update({
            **fields,
            status_column: "done",
            # error_message is shared by all tasks; leave it for any other
            # task that is still in error.
            "updated_at": now_iso(),
        }).eq("id", note_id).eq(status_column, "processing").execute()
        log(f"Pronto: {label.lower()} {note_id}" if res.data
            else f"Cancelado no app: {label.lower()} {note_id}")
        return
    except TaskCancelled:
        log(f"Cancelado no app: {label.lower()} {note_id}")
        return
    except Exception as e:  # noqa: BLE001 - reported on the row
        message = api_error_message(e)
    log(f"Erro ({label.lower()}) {note_id}: {message}")
    await sb.table(TABLE).update({
        status_column: "error",
        "error_message": message[:ERROR_TAIL_CHARS],
        "updated_at": now_iso(),
    }).eq("id", note_id).eq(status_column, "processing").execute()


# --- Previsão de compras (scripts/previsao_compras.py, migration 053) ---

_forecast_table_warned = False


async def forecast_task(sb: AsyncClient, row: dict) -> None:
    global _bot_last_used
    row_id = row["id"]
    claimed = await (
        sb.table(FORECAST_TABLE).update({"status": "processing", "updated_at": now_iso()})
        .eq("id", row_id).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    log(f"Previsão de compras {row_id}...")
    pc = previsao_compras
    try:
        today = date.today()
        days = row.get("days") or pc.DEFAULT_DAYS
        data = await asyncio.to_thread(pc.fetch, SUPABASE_URL, SUPABASE_KEY, today, days,
                                       row["user_id"])
        names = pc.names_of(data)
        classify, model = None, "salvo"
        missing = pc.missing_names(names, pc.saved_groups())
        if missing:
            log(f"Previsão: {len(missing)} nomes novos para agrupar ({FORECAST_MODEL})")
            llm, model = await bot_llm(FORECAST_MODEL)
            classify = pc.llm_classifier(llm)
        try:
            groups = await asyncio.to_thread(pc.load_groups, names, classify)
        finally:
            _bot_last_used = time.monotonic()
        report = pc.build_report(data, groups, today, days)
        res = await sb.table(FORECAST_TABLE).update({
            "status": "done", "report": report, "model": model, "error_message": None,
            "updated_at": now_iso(),
        }).eq("id", row_id).eq("status", "processing").execute()
        log(f"Pronto: previsão {row_id}" if res.data else f"Cancelado no app: previsão {row_id}")
    except Exception as e:  # noqa: BLE001 - reported on the row
        message = api_error_message(e)
        log(f"Erro (previsão) {row_id}: {message}")
        await sb.table(FORECAST_TABLE).update({
            "status": "error", "error_message": message[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", row_id).eq("status", "processing").execute()


async def process_forecasts(sb: AsyncClient) -> None:
    global _forecast_table_warned
    if previsao_compras is None or bot_chat is None:
        return
    try:
        pending = await (
            sb.table(FORECAST_TABLE).select("id, user_id, days")
            .eq("status", "requested").order("created_at").execute()
        )
    except Exception as e:  # noqa: BLE001
        if not table_missing(e):
            raise
        if not _forecast_table_warned:
            _forecast_table_warned = True
            log(f"Tabela {FORECAST_TABLE} não existe: previsão de compras desligada "
                "(rode migrations/053_shopping_forecasts.sql; não precisa reiniciar)")
        return
    for row in pending.data:
        await forecast_task(sb, row)


# --- TIL cards (til_prompt.md, migration 056) ---

_til_table_warned = False


def til_needs(row: dict) -> tuple[bool, bool]:
    """(translate, note): only what the row is still missing. The app
    keeps earlier results on the row, so toggling the note or adding it
    later never redoes the translation, and vice versa."""
    translate = bool(TIL_LANGS.get(row.get("target_lang") or "")) and not row.get("translation")
    note = bool(row.get("want_note")) and not row.get("note")
    return translate, note


def til_message(row: dict, translate: bool, note: bool) -> str:
    target = TIL_LANGS.get(row.get("target_lang") or "")
    if not translate:
        target = '(nenhum: traducao = "")'
    return "\n\n".join([
        f"Idioma de destino: {target}",
        f"Nota de contexto: {'sim' if note else 'não (nota = null)'}",
        f"Texto original:\n\n{row['text']}",
    ])


async def til_task(sb: AsyncClient, row: dict) -> None:
    global _bot_last_used
    row_id = row["id"]
    claimed = await (
        sb.table(TIL_TABLE).update({"status": "processing", "updated_at": now_iso()})
        .eq("id", row_id).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    translate, want_note = til_needs(row)
    if not translate and not want_note:
        await sb.table(TIL_TABLE).update({"status": "done", "updated_at": now_iso()}).eq(
            "id", row_id).eq("status", "processing").execute()
        return
    log(f"TIL {row_id} ({'tradução' if translate else ''}"
        f"{' + ' if translate and want_note else ''}{'nota' if want_note else ''})...")
    try:
        if row.get("model") == "claude":
            llm, name = await assistant_llm(bot_chat.CLAUDE, "low")
        else:
            llm, name = await bot_llm(TIL_MODEL)
        fmt = {"type": "json_schema", "json_schema": {"name": "output", "schema": TIL_SCHEMA,
                                                      "strict": True}}
        system = (TIL_PROMPT + "\n\nResponda só com um JSON que siga este schema:\n"
                  + json.dumps(TIL_SCHEMA, ensure_ascii=False))
        try:
            # A context note is a fact check: let the model think a little.
            reply = await asyncio.to_thread(
                llm.complete, [{"role": "system", "content": system},
                               {"role": "user", "content": til_message(row, translate, want_note)}],
                response_format=fmt, max_tokens=4000,
                think="low" if want_note else False)
        except LocalLLMError as e:
            raise RuntimeError(f"{name} não respondeu: {e}") from e
        finally:
            _bot_last_used = time.monotonic()
        out = json.loads(reply.content)
        fields = {
            "status": "done",
            "source_lang": (out.get("idioma_original") or "").strip().lower()[:5] or None,
            "model_used": answered_by(llm, name),
            "error_message": None,
            "updated_at": now_iso(),
        }
        # Only the parts asked for: a kept translation/note stays as is.
        if translate:
            fields["translation"] = (out.get("traducao") or "").strip() or row["text"]
        if want_note:
            fields["note"] = (out.get("nota") or "").strip() or None
        # Only if still ours and the text wasn't edited meanwhile (an edit
        # puts the row back to 'requested' and it is picked up again).
        res = await sb.table(TIL_TABLE).update(fields).eq("id", row_id).eq(
            "status", "processing").eq("text", row["text"]).execute()
        log(f"Pronto: TIL {row_id}" if res.data else f"TIL mudou no app: {row_id}")
    except Exception as e:  # noqa: BLE001 - reported on the row
        message = api_error_message(e)
        log(f"Erro (TIL) {row_id}: {message}")
        await sb.table(TIL_TABLE).update({
            "status": "error", "error_message": message[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", row_id).eq("status", "processing").execute()


async def process_tils(sb: AsyncClient) -> None:
    global _til_table_warned
    if bot_chat is None:
        return
    try:
        pending = await (
            sb.table(TIL_TABLE).select("id, user_id, text, target_lang, want_note, model, "
                                       "translation, note")
            .eq("status", "requested").order("updated_at").execute()
        )
    except Exception as e:  # noqa: BLE001
        if not table_missing(e):
            raise
        if not _til_table_warned:
            _til_table_warned = True
            log(f"Tabela {TIL_TABLE} não existe: TIL desligado "
                "(rode migrations/056_til_cards.sql; não precisa reiniciar)")
        return
    for row in pending.data:
        await til_task(sb, row)


# --- Receipts (receipt_prompt.md, migration 058) ---

_receipt_status_warned = False


def receipt_purchases(out: dict, user_id: str, job_id: str, today: date) -> tuple[list[dict], str | None]:
    """(purchases rows, warning) from the model's JSON. The warning says the
    lines don't add up to the receipt's total, so the user checks it."""
    day = (out.get("data") or "").strip()
    try:
        day = date.fromisoformat(day).isoformat()
    except ValueError:
        day = today.isoformat()
    store = (out.get("estabelecimento") or "").strip() or None
    rows = []
    for it in out.get("itens") or []:
        name = " ".join((it.get("nome") or "").split())
        if name and standard_name:  # "LEITE PIRACANJUBA UHT 1L" -> "Leite"
            name = standard_name(name) or name
        qty = it.get("quantidade") or 1
        # Whole units bought together, as typed by hand ("Pão x2"); a
        # weight (0.456 kg) stays out of the name.
        if name and float(qty).is_integer() and 2 <= qty <= 99 and " x" not in name:
            name += f" x{int(qty)}"
        value = it.get("valor_total")
        if not value:  # some models leave the line total out
            value = (it.get("quantidade") or 1) * (it.get("valor_unitario") or 0)
        if not name or not value or value <= 0:
            continue
        rows.append({"user_id": user_id, "purchase_date": day, "item": name,
                     "valor": round(float(value), 2), "local": store, "receipt_job_id": job_id})
    warning = None
    total = out.get("total")
    found = round(sum(r["valor"] for r in rows), 2)
    if total and abs(found - total) > 0.05:
        warning = f"Confira: os itens somam {brl(found)}, o cupom diz {brl(total)}"
    return rows, warning


async def receipt_task(sb: AsyncClient, job: dict) -> None:
    global _bot_last_used
    import base64
    job_id = job["id"]
    claimed = await (
        sb.table(RECEIPT_TABLE).update({"status": "processing", "error_message": None,
                                        "updated_at": now_iso()})
        .eq("id", job_id).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    log(f"Cupom {job_id} ({RECEIPT_MODEL})...")
    try:
        image = await sb.storage.from_(RECEIPT_BUCKET).download(job["image_path"])
        llm, name = await bot_llm(RECEIPT_MODEL)
        fmt = {"type": "json_schema", "json_schema": {"name": "cupom", "schema": RECEIPT_SCHEMA,
                                                      "strict": True}}
        content = [
            {"type": "image_url",
             "image_url": {"url": "data:image/jpeg;base64," + base64.b64encode(image).decode()}},
            {"type": "text", "text": RECEIPT_PROMPT + "\n\nResponda só com um JSON que siga este "
                                     "schema:\n" + json.dumps(RECEIPT_SCHEMA, ensure_ascii=False)},
        ]
        try:
            reply = await asyncio.to_thread(
                llm.complete, [{"role": "user", "content": content}],
                response_format=fmt, max_tokens=8000, temperature=0.2, think=False)
        except LocalLLMError as e:
            raise RuntimeError(f"{name} não respondeu: {e}") from e
        finally:
            _bot_last_used = time.monotonic()
        rows, warning = receipt_purchases(json.loads(reply.content), job["user_id"], job_id,
                                          date.today())
        if not rows:
            raise RuntimeError("Nenhum item encontrado no cupom")
        # A retry of a job that already wrote purchases replaces them.
        await sb.table("purchases").delete().eq("receipt_job_id", job_id).execute()
        inserted = await sb.table("purchases").insert(rows).execute()
        await sb.table(RECEIPT_TABLE).update({
            "status": "done", "items_count": len(rows), "error_message": warning,
            "model_used": name, "updated_at": now_iso(),
        }).eq("id", job_id).execute()
        log(f"Pronto: cupom {job_id}, {len(rows)} itens" + (f" ({warning})" if warning else ""))
        if job.get("bot_chat_id"):
            await post_receipt_result(sb, job, name, json.loads(reply.content),
                                      inserted.data, warning)
    except Exception as e:  # noqa: BLE001 - reported on the row
        message = api_error_message(e)
        log(f"Erro (cupom) {job_id}: {message}")
        await sb.table(RECEIPT_TABLE).update({
            "status": "error", "error_message": message[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", job_id).eq("status", "processing").execute()
        if job.get("bot_chat_id"):
            await post_chat_note(sb, job["bot_chat_id"], job["user_id"],
                                 f"Não consegui ler o cupom: {message[:300]}\n\nDá para tentar "
                                 "de novo em Compras > Cupons (Processar).", RECEIPT_MODEL)


def brl(value: float) -> str:
    return f"R$ {value:,.2f}".replace(",", "_").replace(".", ",").replace("_", ".")


def receipt_message(out: dict, rows: list[dict], warning: str | None) -> str:
    """The chat's report of a receipt saved from it (save_receipt)."""
    total = round(sum(r["valor"] for r in rows), 2)
    head = [out.get("estabelecimento") or "", ""]
    try:
        head[1] = date.fromisoformat(rows[0]["purchase_date"]).strftime("%d/%m/%Y")
    except (IndexError, ValueError):
        pass
    where = " · ".join(h for h in head if h)
    lines = [f"🧾 Cupom salvo em Compras{': ' + where if where else ''} — "
             f"{len(rows)} {'item' if len(rows) == 1 else 'itens'}, {brl(total)}.", ""]
    shown = rows[:30]
    lines += [f"- {r['item']}: {brl(r['valor'])}" for r in shown]
    if len(rows) > len(shown):
        lines.append(f"- ... e mais {len(rows) - len(shown)}")
    if warning:
        lines += ["", f"⚠️ {warning}."]
    return "\n".join(lines)


async def post_receipt_result(sb: AsyncClient, job: dict, model: str, out: dict,
                              inserted: list[dict], warning: str | None) -> None:
    """A receipt queued from the chat is done: the items go back to that
    chat, with an undo (deletes the purchases) like the chat's own actions."""
    total = round(sum(r["valor"] for r in inserted), 2)
    action = {"id": uuid.uuid4().hex[:12], "tool": "save_receipt",
              "args": {"receipt_job_id": job["id"]},
              "summary": f"Compras: {len(inserted)} itens do cupom ({brl(total)})",
              "status": "done",
              "rows": [{"table": "purchases", "id": r["id"]} for r in inserted]}
    await post_chat_note(sb, job["bot_chat_id"], job["user_id"],
                         receipt_message(out, inserted, warning), model, [action])


async def post_chat_note(sb: AsyncClient, chat_id: str, user_id: str, text: str,
                         model: str, actions: list[dict] | None = None) -> None:
    """An assistant message the worker writes on its own (no model call).
    Never fails the job it reports on."""
    row = {"chat_id": chat_id, "user_id": user_id, "role": "assistant", "content": text}
    attempts = [{**row, "model": model, "actions": actions}, {**row, "model": model}, row]
    for i, r in enumerate(attempts):
        try:
            await sb.table(BOT_TABLE).insert(r).execute()
            return
        except Exception as e:  # noqa: BLE001
            if not column_missing(e) or i == len(attempts) - 1:
                log(f"Chat: não consegui avisar no chat {chat_id}: {e}")
                return


async def process_receipts(sb: AsyncClient) -> None:
    if bot_chat is None:
        return
    pending = await (
        sb.table(RECEIPT_TABLE).select("*")  # bot_chat_id only after 059
        .eq("status", "requested").order("updated_at").execute()
    )
    for job in pending.data:
        await receipt_task(sb, job)


# --- Bot chats (bot_chat.py, speech.py) ---

BOT_AUDIO_BUCKET = "bot-audio"

_bot_server = None
_bot_last_used = 0.0
_bot_table_warned = False


async def stop_bot_server() -> None:
    global _bot_server
    if _bot_server is not None:
        srv, _bot_server = _bot_server, None
        await asyncio.to_thread(srv.stop)
        log("Modelo do chat descarregado")


def bot_idle_left() -> float | None:
    """Seconds until the chat model should be unloaded; None if not loaded."""
    if _bot_server is None:
        return None
    limit = (bot_chat.QFN_IDLE_SECONDS if _bot_server.name == "qwen3.8-flash-next"
             else bot_chat.BOT_IDLE_SECONDS)
    return limit - (time.monotonic() - _bot_last_used)


# Model name -> monotonic time it last failed to start (see bot_llm).
_bot_failed: dict[str, float] = {}


def bot_fallback(name: str) -> str | None:
    """The model to try when `name` won't start: a lighter build of it
    (bot_chat.FALLBACK, e.g. Q8 -> Q4), else the default (9B); None for
    the default itself."""
    if name == bot_chat.BOT_MODEL:
        return None
    return bot_chat.FALLBACK.get(name) or bot_chat.BOT_MODEL


async def bot_llm(wanted: str | None):
    """A local model, loading it if needed (swapping out another one).
    If it won't start (crash, e.g. out of RAM, or load timeout), walks
    bot_fallback(): Q8 -> Q4 -> default (9B). Returns (llm, name)."""
    global _bot_server
    name = bot_chat.pick_model(wanted)
    if name == bot_chat.CLAUDE:
        name = bot_chat.BOT_MODEL
    # Skip models that failed recently (never the default: nothing is after it).
    while ((nxt := bot_fallback(name)) is not None
           and time.monotonic() - _bot_failed.get(name, -1e9) < bot_chat.FAILED_SKIP_SECONDS):
        name = nxt
    if _bot_server is not None and _bot_server.name != name:
        await stop_bot_server()
    if _bot_server is None:
        srv = bot_chat.server(name)
        log(f"Carregando modelo do chat ({name})...")
        try:
            await asyncio.to_thread(srv.start)
        except LocalLLMError as e:
            nxt = bot_fallback(name)
            if nxt is None:
                raise RuntimeError(f"Modelo local ({name}) não subiu: {e}") from e
            _bot_failed[name] = time.monotonic()
            log(f"{name} não subiu ({e}); tentando {nxt}")
            return await bot_llm(nxt)
        _bot_failed.pop(name, None)
        _bot_server = srv
    return _bot_server.llm, _bot_server.name


_claude_client = None  # set in main()
_profile_column_warned = False


async def assistant_model(sb: AsyncClient, user_id: str, chat_model: str | None = None) -> str:
    """The model picked in the app's assistant chat (profiles.assistant_model,
    migration 050); before 050, the chat's own (049); else the default."""
    global _profile_column_warned
    picked = None
    try:
        res = await sb.table("profiles").select("assistant_model").eq("id", user_id).execute()
        picked = res.data[0]["assistant_model"] if res.data else None
    except Exception as e:  # noqa: BLE001
        if not column_missing(e):
            raise
        if not _profile_column_warned:
            _profile_column_warned = True
            log("profiles.assistant_model não existe: cada parte usa o modelo padrão "
                "(rode migrations/050_assistant_model_and_chat_actions.sql)")
    return bot_chat.pick_model(picked or chat_model)


async def assistant_llm(wanted: str | None, effort: str = "low"):
    """(llm, name) for a model from assistant_model(): Claude through the
    API (answered by the local default if Claude can't be reached), or a
    local model via bot_llm()."""
    if bot_chat.pick_model(wanted) != bot_chat.CLAUDE:
        return await bot_llm(wanted)
    if ClaudeLLM is None or _claude_client is None:
        log("Claude indisponível; usando o modelo local")
        return await bot_llm(bot_chat.BOT_MODEL)
    loop = asyncio.get_running_loop()

    def fallback():
        # Runs in the model's thread; the server lives on the loop.
        log(f"Claude inacessível; usando {bot_chat.BOT_MODEL}")
        return asyncio.run_coroutine_threadsafe(
            bot_llm(bot_chat.BOT_MODEL), loop).result(agent.STRATA_LOAD_SECONDS)[0]

    return ClaudeLLM(_claude_client, effort=effort, fallback=fallback), bot_chat.CLAUDE


def answered_by(llm, name: str) -> str:
    """Model that actually answered (Claude may have fallen back)."""
    return getattr(llm, "used", None) or name


async def process_bot_messages(sb: AsyncClient) -> None:
    global _bot_last_used, _bot_table_warned
    if bot_chat is None:
        return
    try:
        pending = await (
            sb.table(BOT_TABLE).select("id, chat_id, created_at, content, context, audio_path, "
                                       "bot_chats(kind)")
            .eq("role", "user").eq("status", "requested").order("created_at").execute()
        )
    except Exception as e:  # noqa: BLE001
        if not table_missing(e):
            raise
        if not _bot_table_warned:
            _bot_table_warned = True
            log(f"Tabela {BOT_TABLE} não existe: chat com o assistente desligado "
                "(rode migrations/047_bot_chats.sql; não precisa reiniciar)")
        return
    for msg in pending.data:
        msg["kind"] = (msg.pop("bot_chats", None) or {}).get("kind")
        # Claude Code chats (062) are answered by code_chat.process.
        if msg["kind"] == "code":
            continue
        if bot_chat.context_op(msg.get("context")) == "full_review":
            await full_review_task(sb, msg)
            continue
        await answer_bot_message(sb, msg)
        _bot_last_used = time.monotonic()


# Columns of bot_chats per migration; older servers just get fewer settings.
BOT_CHAT_COLUMNS = [
    "user_id, stt_engine, stt_language, tts_voice, model",  # 049
    "user_id, stt_engine, stt_language, tts_voice",         # 048
    "user_id",                                             # 047
]


def column_missing(e: Exception) -> bool:
    return "does not exist" in str(e) or "42703" in str(e)


async def bot_chat_settings(sb: AsyncClient, chat_id: str) -> dict:
    for columns in BOT_CHAT_COLUMNS:
        try:
            res = await sb.table("bot_chats").select(columns).eq("id", chat_id).execute()
            break
        except Exception as e:  # noqa: BLE001
            if not column_missing(e) or columns == BOT_CHAT_COLUMNS[-1]:
                raise
    if not res.data:
        raise RuntimeError("conversa apagada")
    return res.data[0]


async def transcribe_bot_audio(sb: AsyncClient, msg: dict, chat: dict) -> str:
    audio = await sb.storage.from_(BOT_AUDIO_BUCKET).download(msg["audio_path"])
    if len(audio) < MIN_AUDIO_BYTES:
        raise RuntimeError("Áudio vazio - a gravação falhou no celular")
    with tempfile.TemporaryDirectory(prefix="bot_audio_") as tmp:
        local = Path(tmp) / f"{msg['id']}{Path(msg['audio_path']).suffix or '.m4a'}"
        local.write_bytes(audio)
        if chat.get("stt_engine") == "whisper":
            # WhisperX needs the GPU: the chat model goes first.
            await stop_bot_server()
            log(f"Chat: transcrevendo {msg['id']} (WhisperX)...")
            return await asyncio.to_thread(
                run_whisperx, local, Path(tmp), chat.get("stt_language") or WHISPER_LANGUAGE)
        log(f"Chat: transcrevendo {msg['id']} (Parakeet)...")
        return await asyncio.to_thread(speech.transcribe_parakeet, local)


async def speak_reply(sb: AsyncClient, text: str, chat: dict, chat_id: str,
                      reply_id: str, sentences=None) -> dict:
    """Kokoro the reply into the bucket; {} if TTS is unavailable or fails
    (the text answer still goes out)."""
    if speech is None:
        return {}
    try:
        with tempfile.TemporaryDirectory(prefix="bot_tts_") as tmp:
            out = Path(tmp) / "reply.m4a"
            if sentences:
                seconds = await asyncio.to_thread(sentences.finish, text, out)
            else:
                seconds = await asyncio.to_thread(speech.synthesize, text, chat.get("tts_voice"), out)
            path = f"{chat['user_id']}/{chat_id}/{reply_id}.m4a"
            await sb.storage.from_(BOT_AUDIO_BUCKET).upload(
                path, out.read_bytes(),
                {"content-type": "audio/mp4", "upsert": "true"})
        return {"audio_path": path, "audio_seconds": round(seconds, 1)}
    except Exception as e:  # noqa: BLE001
        log(f"Chat: TTS falhou ({e}); resposta só em texto")
        return {}


TODO_COLUMNS = ("id, title, is_completed, category_id, sort_order, created_at, completed_at, "
                "today_on")


async def chat_files(sb: AsyncClient, user_id: str, chat_id: str, llm, name: str,
                     args: dict, attachments: list[dict]) -> str:
    """bot_tools.FILES: documents and slides (bot_files.py). The writing is a
    separate call to the same model; outputs are attached to the reply."""
    try:
        if name == "list_files":
            return await bot_files.list_text(sb, user_id)
        log(f"Chat: {name} {args.get('title') or args.get('file') or ''}...")
        if name in ("create_document", "create_slides"):
            kind = "document" if name == "create_document" else "slides"
            text, files = await bot_files.create(sb, user_id, chat_id, llm, kind,
                                                 args.get("title") or "", args.get("brief") or "")
        else:
            text, files = await bot_files.edit(sb, user_id, llm, args.get("file") or "",
                                               args.get("instructions") or "")
        attachments.extend(files)
        log(f"Chat: {text}")
        return text
    except bot_files.FileError as e:
        return f"Não consegui gerar o arquivo: {e}"
    except Exception as e:  # noqa: BLE001
        if table_missing(e):
            return "Documentos ainda não ativados (falta a migração 052 no Supabase)."
        raise


async def chat_notes(sb: AsyncClient, user_id: str, name: str, args: dict) -> str:
    """bot_tools.NOTES: search_notes, read_note (bot_notes.py)."""
    try:
        if name == "search_notes":
            return await bot_notes.search_text(sb, user_id, args.get("query") or "",
                                               args.get("scope") or "starred")
        return await bot_notes.read_text(sb, user_id, args.get("note") or "")
    except Exception as e:  # noqa: BLE001
        if table_missing(e):
            return "Notas ainda não ativadas (falta a migração 055 no Supabase)."
        raise


NO_PHARMACY = "Farmácia ainda não ativada (falta a migração 068 no Supabase)."


async def chat_read(sb: AsyncClient, user_id: str, name: str, args: dict) -> str:
    """bot_tools.READS: pantry, recipes, trends, news (bot_data.py), pharmacy
    (bot_health.py)."""
    if name in bot_health.READS:
        try:
            return await bot_health.READS[name](sb, user_id, args)
        except Exception as e:  # noqa: BLE001
            if table_missing(e):
                return NO_PHARMACY
            raise
    if name == "get_pantry":
        return await bot_data.pantry_text(sb, user_id, args.get("days"))
    if name == "get_recipes":
        return await bot_data.recipes_text(sb, user_id, args.get("query") or "")
    if name == "get_trends":
        return await bot_data.trends_text(sb, user_id, args.get("metric") or "",
                                          args.get("days") or 30)
    if name == "get_news":
        return await bot_data.news_text(args.get("limit") or 8)
    return f"Ferramenta desconhecida: {name}"


# Which todo each number of a chat's last full review was ("apaga o 37"):
# {chat id: [todo ids in order]}. Only ids, only on this PC.
REVIEW_NUMBERS = Path(__file__).with_name("review_numbers.json")
REVIEW_CHATS = 20  # chats remembered


def review_numbers() -> dict[str, list[str]]:
    try:
        return json.loads(REVIEW_NUMBERS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def save_review_numbers(chat_id: str, ids: list[str]) -> None:
    saved = review_numbers()
    saved.pop(chat_id, None)
    saved[chat_id] = ids
    try:
        REVIEW_NUMBERS.write_text(json.dumps(dict(list(saved.items())[-REVIEW_CHATS:])),
                                  encoding="utf-8")
    except OSError as e:
        log(f"Análise completa: números não salvos ({e})")


async def fetch_todos_text(sb: AsyncClient, user_id: str, order: str = "app",
                           limit: int = 40, page: int = 1, search: list | None = None,
                           numbers: list[int] | None = None, chat_id: str = "") -> str:
    """The user's todo list for the chat model (bot_tools.get_todos): their
    own plus the ones shared with them, open ones and those ticked today.
    search / numbers: only the items asked for, from the whole list."""
    mine = f"user_id.eq.{user_id},assignee_ids.cs.{{{user_id}}}"
    start = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0)
    open_rows = await (sb.table("todos").select(TODO_COLUMNS).or_(mine)
                       .eq("is_archived", False).eq("is_completed", False).execute())
    done_rows = await (sb.table("todos").select(TODO_COLUMNS).or_(mine)
                       .eq("is_archived", False).eq("is_completed", True)
                       .gte("completed_at", start.isoformat()).execute())
    cats = await sb.table("todo_categories").select("id, name").eq("user_id", user_id).execute()
    names = {c["id"]: c["name"] for c in cats.data}
    today = start.date()
    parts = []
    if numbers:
        parts.append(bot_tools.numbered_todos(open_rows.data, names,
                                              review_numbers().get(chat_id) or [], numbers, today))
    if search:
        parts.append(bot_tools.search_todos(open_rows.data, names, search, today))
    if parts:
        return "\n\n".join(parts)
    return bot_tools.todos_text(open_rows.data + done_rows.data, names,
                                limit=limit, order=order, page=page, refs=True)


async def fetch_habits(sb: AsyncClient, user_id: str) -> tuple[list[dict], list[dict]]:
    return await bot_data.fetch_habits(sb, user_id)


def _find_habit(habits: list[dict], name: str) -> dict | None:
    key = name.strip().casefold()
    for h in habits:
        if h["name"].strip().casefold() == key:
            return h
    hits = [h for h in habits if key and (key in h["name"].casefold()
                                          or h["name"].casefold() in key)]
    return hits[0] if len(hits) == 1 else None


OTHER_DAY = re.compile(
    r"\b(ontem|anteontem|yesterday|segunda|ter[çc]a|quarta|quinta|sexta|s[áa]bado|domingo|"
    r"monday|tuesday|wednesday|thursday|friday|saturday|sunday|dia \d{1,2})\b", re.I)


async def log_habit(sb: AsyncClient, user_id: str, args: dict, habits: list[dict],
                    logs: list[dict], actions: list[dict], said: str = "") -> str:
    """log_habit from the chat: complete the habit's goal for the period
    (or log the amount said) on today or the day said. said: the user's
    message; small models tend to drop "ontem", so a call without a date
    for a message that names another day is sent back instead of saved."""
    if not args.get("date") and OTHER_DAY.search(said):
        return ("Não registrei: a mensagem cita outro dia. Chame log_habit de novo com "
                "date ('yesterday', 'friday', YYYY-MM-DD), ou date='today' se foi hoje.")
    h = _find_habit(habits, str(args.get("habit") or ""))
    if h is None:
        return ("Não achei esse hábito. Hábitos: "
                + ", ".join(x["name"] for x in habits) + ". Pergunte qual é.")
    today = datetime.now().astimezone().date()
    day = today
    if args.get("date"):
        day = agent.resolve_day(args["date"], today, future=False)
        if day is None or day > today:
            return f"Dia inválido: {args['date']}. Pergunte o dia ao usuário."
    goal = float(h.get("goal_target") or 1)
    done = bot_tools.habit_done(h, logs, day)
    unit = bot_tools.habit_unit(h)
    try:
        value = float(args["amount"]) if args.get("amount") not in (None, "") else goal - done
    except (TypeError, ValueError):
        return f"Quantidade inválida: {args.get('amount')}"
    if value <= 0:
        return (f"{h['name']} já estava completo ({bot_tools._num(done)}/"
                f"{bot_tools._num(goal)} {unit}); nada registrado.")
    res = await sb.table("habit_logs").insert({
        "user_id": user_id, "habit_id": h["id"], "log_date": day.isoformat(),
        "value": round(value, 2),
    }).execute()
    logs.append({"habit_id": h["id"], "log_date": day.isoformat(), "value": value})
    total = done + value
    summary = (f"Hábito: {h['name']} +{bot_tools._num(round(value, 2))} {unit}"
               + (" ✓" if total >= goal else f" ({bot_tools._num(total)}/{bot_tools._num(goal)})")
               + ("" if day == today else f" em {day:%d/%m}"))
    actions.append({"id": uuid.uuid4().hex[:12], "tool": "log_habit",
                    "args": {"habit": h["name"], "value": value, "date": day.isoformat()},
                    "summary": summary, "status": "done",
                    "rows": [{"table": "habit_logs", "id": r["id"]} for r in res.data]})
    log(f"Chat: {summary}")
    return f"Feito: {summary}"


async def chat_action(sb: AsyncClient, user_id: str, owner_id: str, cats: list[dict],
                      name: str, args: dict, actions: list[dict],
                      habits: tuple[list[dict], list[dict]] = ([], []), said: str = "") -> str:
    """Run one action tool from the chat (bot_tools.ACTIONS). Same checks and
    inserts as the voice-note assistant; anything the checks don't like is
    sent back to the model to ask about instead of being saved. Returns the
    text the model sees."""
    now = datetime.now().astimezone()
    if name in bot_data.TODO_BATCHES:
        fn = bot_data.edit_todos if name == "edit_todos" else bot_data.merge_todos
        text = await fn(sb, user_id, args, actions)
        log(f"Chat: {name}: {text}")
        return text
    if name in ("log_weight", "log_meter") or name in bot_data.TODO_EDITS:
        if name == "log_weight":
            text, action = await bot_data.log_weight(sb, user_id, args)
        elif name == "log_meter":
            text, action = await bot_data.log_meter(sb, user_id, args)
        else:
            text, action = await bot_data.edit_todo(sb, user_id, name, args)
        if action:
            actions.append(action)
            log(f"Chat: {action['summary']}")
        return text
    if name == "log_habit":
        return await log_habit(sb, user_id, args, habits[0], habits[1], actions, said)
    if name in bot_health.ACTIONS:
        if name in ("log_dose", "log_health_event") and not args.get("date") \
                and OTHER_DAY.search(said):
            return (f"Não registrei: a mensagem cita outro dia. Chame {name} de novo com date "
                    "('yesterday', 'friday', YYYY-MM-DD), ou date='today' se foi hoje.")
        try:
            text, action = await bot_health.ACTIONS[name](sb, user_id, args)
        except Exception as e:  # noqa: BLE001
            if table_missing(e):
                return NO_PHARMACY
            raise
        if action:
            actions.append(action)
            log(f"Chat: {action['summary']}")
        return text
    if name in ("save_note", "append_note"):
        try:
            fn = bot_notes.save_note if name == "save_note" else bot_notes.append_note
            text, action = await fn(sb, user_id, args)
        except Exception as e:  # noqa: BLE001
            if table_missing(e):
                return "Notas ainda não ativadas (falta a migração 055 no Supabase)."
            raise
        if action:
            actions.append(action)
            log(f"Chat: {action['summary']}")
        return text
    if name == "save_pantry":
        items, seen = [], set()
        for it in args.get("items") or []:
            nome = str((it or {}).get("nome") or "").strip() if isinstance(it, dict) else ""
            if nome and nome.casefold() not in seen:
                seen.add(nome.casefold())
                items.append({"user_id": user_id, "name": nome,
                              "quantity": str(it.get("quantidade") or "").strip() or None,
                              "seen_on": now.date().isoformat()})
        if not items:
            return "Nada salvo: nenhum item."
        res = await sb.table("pantry_items").insert(items).execute()
        summary = f"Cozinha: {agent._list_summary([i['name'] for i in items])}"
        actions.append({"id": uuid.uuid4().hex[:12], "tool": name, "args": {"items": items},
                        "summary": summary, "status": "done",
                        "rows": [{"table": "pantry_items", "id": r["id"]} for r in res.data]})
        return f"Feito: {summary}"
    checked = agent.check(name, args, now, [c["name"] for c in cats])
    if checked is None:
        return "Nada feito: faltaram dados (itens, valores ou título). Pergunte ao usuário."
    clean, summary, problems = checked
    if problems:
        return (f"Não salvei ({'; '.join(problems)}). Confirme com o usuário e tente de novo "
                "com os dados corrigidos.")
    action = {"id": uuid.uuid4().hex[:12], "tool": name, "args": clean, "summary": summary,
              "status": "done", "rows": []}
    action["rows"] = await agent.execute(
        sb, action, {"id": None, "user_id": user_id}, owner_id,
        {c["name"].casefold(): c["id"] for c in cats})
    actions.append(action)
    log(f"Chat: {summary}")
    return f"Feito: {summary}"


BOT_IMAGE_BUCKET = "bot-images"


async def load_chat_photos(sb: AsyncClient, history: list[dict]) -> dict[str, bytes]:
    """Downloads the chat's recent photos (bot_chat.recent_photos) and puts
    them on their messages as data URLs for bot_chat.build_messages.
    Returns path -> bytes (also used by save_receipt)."""
    import base64
    out: dict[str, bytes] = {}
    for path in bot_chat.recent_photos(history):
        try:
            out[path] = await sb.storage.from_(BOT_IMAGE_BUCKET).download(path)
        except Exception as e:  # noqa: BLE001 - the model is told it can't see it
            log(f"Chat: foto {path} indisponível ({e})")
    for m in history:
        mine = {p: out[p] for p in (m.get("image_paths") or []) if p in out}
        if mine:
            m["images"] = {p: f"data:{image_type(p)};base64," + base64.b64encode(b).decode()
                           for p, b in mine.items()}
    if out:
        log(f"Chat: {len(out)} foto(s) anexada(s)")
    return out


def image_type(path: str) -> str:
    ext = Path(path).suffix.lower().lstrip(".")
    return {"png": "image/png", "webp": "image/webp", "gif": "image/gif",
            "heic": "image/heic"}.get(ext, "image/jpeg")


async def chat_receipt(sb: AsyncClient, user_id: str, chat_id: str, history: list[dict],
                       photo_bytes: dict[str, bytes], args: dict, made: list[str]) -> str:
    """save_receipt: queues each photo as a receipt job (the same reading as
    Compras > Cupons, receipt_task), linked to this chat so the result is
    posted back here."""
    photos = bot_chat.photo_paths(history)
    latest = [p for p in (history[-1].get("image_paths") or [])] if history else []
    raw = args.get("fotos") or []
    try:
        numbers = [int(n) for n in (raw if isinstance(raw, list) else [raw])]
    except (TypeError, ValueError):
        return f"Números de foto inválidos: {raw}"
    if numbers:
        bad = [n for n in numbers if not 1 <= n <= len(photos)]
        if bad:
            return (f"Não existe Foto {bad[0]} (há {len(photos)} foto(s) nesta conversa). "
                    "Use o número que aparece em [Foto N].")
        paths = [photos[n - 1] for n in numbers]
    else:
        paths = latest
    if not paths:
        return "A mensagem mais recente não tem foto. Diga o número da foto do cupom."
    queued = []
    for path in dict.fromkeys(paths):
        data = photo_bytes.get(path) or await sb.storage.from_(BOT_IMAGE_BUCKET).download(path)
        job_id = str(uuid.uuid4())
        image_path = f"{user_id}/{job_id}.jpg"
        await sb.storage.from_(RECEIPT_BUCKET).upload(
            image_path, data, {"content-type": image_type(path), "upsert": "true"})
        try:
            await sb.table(RECEIPT_TABLE).insert({
                "id": job_id, "user_id": user_id, "image_path": image_path,
                "status": "requested", "bot_chat_id": chat_id}).execute()
        except Exception as e:  # noqa: BLE001
            await sb.storage.from_(RECEIPT_BUCKET).remove([image_path])
            if column_missing(e) or "bot_chat_id" in str(e):
                return ("Não dá para salvar cupons pelo chat ainda (falta a migração 059 "
                        "no Supabase); ele pode usar Compras > Cupons.")
            raise
        made.append(job_id)
        queued.append(f"Foto {photos.index(path) + 1}")
    log(f"Chat: cupom(ns) na fila: {', '.join(queued)}")
    return (f"Feito: {len(queued)} cupom(ns) enviado(s) para leitura ({', '.join(queued)}). "
            "Os itens entram em Compras em 1-2 minutos e o resultado chega numa mensagem "
            "nova aqui. Responda só isso, sem inventar itens ou valores.")


async def drop_receipt_jobs(sb: AsyncClient, job_ids: list[str]) -> None:
    """Undo save_receipt when its answer is cancelled or fails."""
    for job_id in job_ids:
        try:
            res = await (sb.table(RECEIPT_TABLE).delete().eq("id", job_id)
                         .eq("status", "requested").execute())
            for row in res.data or []:
                await sb.storage.from_(RECEIPT_BUCKET).remove([row["image_path"]])
        except Exception as e:  # noqa: BLE001
            log(f"Chat: não consegui tirar o cupom {job_id} da fila: {e}")


async def bot_history(sb: AsyncClient, chat_id: str, until: str):
    """The chat so far, minus messages the user deleted (archived, 057),
    with their photos (059). Each missing migration is noticed once."""
    global HAS_057, HAS_059
    while True:
        columns = "role, content, context, status, created_at" + (", image_paths" if HAS_059 else "")
        query = sb.table(BOT_TABLE).select(columns).eq("chat_id", chat_id).lte("created_at", until)
        if HAS_057:
            query = query.is_("archived_at", "null")
        try:
            return await query.order("created_at").execute()
        except Exception as e:  # noqa: BLE001
            if not column_missing(e):
                raise
            if HAS_059 and "image_paths" in str(e):
                HAS_059 = False
                log("Migração 059 não aplicada: fotos no chat do assistente desligadas "
                    "(rode migrations/059_bot_images_and_chat_receipts.sql)")
            elif HAS_057:
                HAS_057 = False
                log("Migração 057 não aplicada: mensagens apagadas no app ainda vão para o "
                    "modelo (rode migrations/057_message_archive_and_heartbeat.sql)")
            elif HAS_059:
                HAS_059 = False
            else:
                raise


_audio_tasks = set()


async def attach_audio(sb, text, chat, chat_id, reply_id, sentences):
    # The message and its actions are already committed. TTS errors must
    # never trigger rollback or turn a completed request into a failure.
    try:
        audio = await speak_reply(sb, text, chat, chat_id, reply_id, sentences)
        if audio:
            await (sb.table(BOT_TABLE).update(audio).eq("id", reply_id)
                   .eq("chat_id", chat_id).eq("role", "assistant").execute())
    except Exception as exc:
        log(f"Chat audio unavailable: {type(exc).__name__}")


class ChatPreview:
    """Coalesce snapshots without blocking inference on database writes.

    While processing only, error_message is unused. A tagged value there
    works on existing deployments and is cleared on every terminal state.
    """
    def __init__(self, sb, msg_id):
        self.sb, self.msg_id = sb, msg_id
        self.latest = ""
        self.loop = asyncio.get_running_loop()
        self.ready = asyncio.Event()

    def publish(self, text):
        self.loop.call_soon_threadsafe(self._set, text)

    def _set(self, text):
        self.latest = text
        self.ready.set()

    async def run(self):
        try:
            while True:
                await self.ready.wait()
                self.ready.clear()
                value = "preview:" + self.latest if self.latest else None
                await (self.sb.table(BOT_TABLE).update({"error_message": value})
                       .eq("id", self.msg_id).eq("status", "processing").execute())
                await asyncio.sleep(0.35)
        except Exception as exc:
            log(f"Chat preview unavailable: {type(exc).__name__}")


async def answer_bot_message(sb: AsyncClient, msg: dict) -> None:
    global _bot_last_used
    msg_id = msg["id"]
    actions: list[dict] = []
    attachments: list[dict] = []
    receipt_jobs: list[str] = []  # queued by save_receipt
    claimed = await (
        sb.table(BOT_TABLE).update({"status": "processing", "error_message": None, "updated_at": now_iso()})
        .eq("id", msg_id).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    log(f"Chat: respondendo {msg_id}...")
    try:
        chat = await bot_chat_settings(sb, msg["chat_id"])
        spoken = bool(msg.get("audio_path"))
        # Asked through Alexa (063): she reads the answer out, so it gets the
        # spoken style, but no Kokoro audio.
        alexa = msg.get("kind") == "alexa"
        if spoken and not (msg.get("content") or "").strip():
            if speech is None and chat.get("stt_engine") != "whisper":
                raise RuntimeError("Parakeet indisponível no PC (pip install -r requirements.txt)")
            transcript = (await transcribe_bot_audio(sb, msg, chat)).strip()
            if not transcript:
                raise RuntimeError("Não deu para entender nada no áudio")
            # Shown under the audio right away, before the answer is ready.
            await sb.table(BOT_TABLE).update({
                "content": transcript, "updated_at": now_iso(),
            }).eq("id", msg_id).execute()
        uid = chat["user_id"]

        async def categories():
            owner = await target_list(sb, uid)
            rows = await (sb.table("purchase_categories").select("id, name")
                          .eq("user_id", owner).execute())
            return owner, rows.data

        async def prepare_history():
            history = await bot_history(sb, msg["chat_id"], msg["created_at"])
            said = (history.data[-1].get("content") or "") if history.data else ""

            async def notes():
                if said.strip():
                    try:
                        return await bot_notes.context_for(sb, uid, said)
                    except Exception as exc:
                        if not table_missing(exc):
                            log(f"Chat: notes unavailable ({type(exc).__name__})")
                return None
            photos, found = await asyncio.gather(load_chat_photos(sb, history.data), notes())
            if found:
                history.data[-1]["notes"] = found
            return history, said, photos

        (history, said, photo_bytes), wanted, (owner_id, cats) = await asyncio.gather(
            prepare_history(), assistant_model(sb, uid, chat.get("model")), categories())
        if photo_bytes and not bot_chat.has_vision(wanted):
            wanted = bot_chat.VISION_MODEL
        llm, model = await assistant_llm(wanted)
        loop = asyncio.get_running_loop()

        def on_loop(coro, timeout: float = 30):
            # Called from the model's thread; the Supabase client lives on the loop.
            return asyncio.run_coroutine_threadsafe(coro, loop).result(timeout)

        # The model thread requests fresh habit data only if the turn needs it.
        habits = None

        def habit_data():
            nonlocal habits
            if habits is None:
                habits = on_loop(fetch_habits(sb, uid))
            return habits

        def act(name: str, args: dict) -> str:
            data = habit_data() if name == "log_habit" else ([], [])
            return on_loop(chat_action(sb, uid, owner_id, cats, name, args, actions, data, said),
                           300 if name in bot_data.TODO_BATCHES else 30)

        def on_tool(name: str, args: dict) -> None:
            log(f"Chat: {name}({json.dumps(args, ensure_ascii=False)})")

        ctx = bot_tools.ToolContext(
            get_todos=lambda order="app", limit=40, **more: on_loop(
                fetch_todos_text(sb, chat["user_id"], order, limit, chat_id=msg["chat_id"],
                                 **more)),
            act=act, categories=[c["name"] for c in cats],
            get_habits=lambda: bot_tools.habits_text(*habit_data(), datetime.now().astimezone().date()),
            read=lambda name, args: on_loop(chat_read(sb, chat["user_id"], name, args), 60),
            notes=lambda name, args: on_loop(chat_notes(sb, chat["user_id"], name, args), 60),
            files=lambda name, args: on_loop(chat_files(
                sb, chat["user_id"], msg["chat_id"], llm, name, args, attachments),
                bot_files.BUILD_TIMEOUT * 3),
            receipt=(lambda args: on_loop(chat_receipt(
                sb, chat["user_id"], msg["chat_id"], history.data, photo_bytes, args,
                receipt_jobs), 120)) if bot_chat.photo_paths(history.data) else None)
        preview = ChatPreview(sb, msg_id)
        sentences = speech.SentenceAudio(chat.get("tts_voice")) if spoken and speech else None

        def publish(text):
            preview.publish(text)
            if sentences:
                try:
                    sentences.preview(text)
                except Exception as exc:
                    log(f"Speech preview unavailable: {type(exc).__name__}")

        writer = asyncio.create_task(preview.run())
        try:
            text = await asyncio.to_thread(
                bot_chat.answer, llm, history.data, None, spoken or alexa, ctx, on_tool,
                None if alexa else publish)
        except LocalLLMError as e:
            raise RuntimeError(f"Modelo não respondeu: {e}") from e
        finally:
            writer.cancel()
            await asyncio.gather(writer, return_exceptions=True)
            _bot_last_used = time.monotonic()
        model = answered_by(llm, model)
        reply_id = str(uuid.uuid4())
        # Cancelled in the app (status moved off 'processing'): drop it.
        still = await (sb.table(BOT_TABLE).select("id").eq("id", msg_id)
                       .eq("status", "processing").execute())
        if not still.data:
            # Nobody will see this reply: take back what it did, newest first
            # (two edits of the same todo must end at its original text).
            for a in reversed(actions):
                await bot_data.undo(sb, a)
            await drop_receipt_jobs(sb, receipt_jobs)
            log(f"Chat: cancelado no app {msg_id}")
            return
        reply = {
            "id": reply_id,
            "chat_id": msg["chat_id"],
            "user_id": chat["user_id"],
            "role": "assistant",
            "content": text,
        }
        # Newest schema first: actions (050), model (049).
        # Newest schema first: attachments (052), actions (050), model (049).
        attempts = [{**reply, "model": model, "actions": actions or None,
                     "attachments": attachments or None},
                    {**reply, "model": model, "actions": actions or None},
                    {**reply, "model": model}, reply]
        for i, row in enumerate(attempts):
            try:
                await sb.table(BOT_TABLE).insert(row).execute()
                break
            except Exception as e:  # noqa: BLE001
                if not column_missing(e) or i == len(attempts) - 1:
                    raise
        await sb.table(BOT_TABLE).update({
            "status": "done", "error_message": None, "updated_at": now_iso(),
        }).eq("id", msg_id).execute()
        log(f"Chat: pronto {msg_id} ({model}, {len(text)} caracteres)")
        if sentences:
            task = asyncio.create_task(attach_audio(sb, text, chat, msg["chat_id"], reply_id, sentences))
            _audio_tasks.add(task)
            task.add_done_callback(_audio_tasks.discard)
        if alexa:
            await alexa_announce_late(sb, msg, text)
        await name_new_chat(sb, msg["chat_id"], llm, history.data, text)
        _bot_last_used = time.monotonic()
    except Exception as e:  # noqa: BLE001 - reported on the message
        log(f"Erro (chat) {msg_id}: {e}")
        # No reply to undo them from: don't leave half a request saved.
        for a in reversed(actions):
            try:
                await bot_data.undo(sb, a)
            except Exception as undo_error:  # noqa: BLE001
                log(f"Chat: não consegui desfazer {a['summary']}: {undo_error}")
        await drop_receipt_jobs(sb, receipt_jobs)
        await sb.table(BOT_TABLE).update({
            "status": "error",
            "error_message": str(e)[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", msg_id).eq("status", "processing").execute()


async def full_review_task(sb: AsyncClient, msg: dict) -> None:
    """The chat's "Análise completa" button (full_review.py): all open todos
    and the recent meetings in one request, to a model with room for them
    (full_review.review_model). No fallback: it wouldn't fit in the 9B, and
    a local pick must not send the data to Claude."""
    msg_id = msg["id"]
    srv = None
    claimed = await (
        sb.table(BOT_TABLE).update({"status": "processing", "updated_at": now_iso()})
        .eq("id", msg_id).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    try:
        if full_review is None:
            raise RuntimeError("Análise completa indisponível no PC (veja o log do worker)")
        chat = await bot_chat_settings(sb, msg["chat_id"])
        data, covered, numbered = await full_review.review_data(sb, chat["user_id"])
        model = full_review.review_model(
            await assistant_model(sb, chat["user_id"], chat.get("model")))
        log(f"Análise completa {msg_id}: {covered}, {len(data)} caracteres ({model})...")
        if model == bot_chat.CLAUDE:
            if ClaudeLLM is None or _claude_client is None:
                raise RuntimeError("Claude indisponível no PC agora")
            llm = ClaudeLLM(_claude_client, effort=full_review.EFFORT)
        else:
            # Its own server object, not the chat's (that one has BOT_CTX):
            # uses the shared queue when it's running, else starts the model.
            await stop_bot_server()
            srv = agent.ModelServer(model, ctx=full_review.CTX, timeout=full_review.TIMEOUT)
            llm = await asyncio.to_thread(srv.start)
        text = await asyncio.to_thread(full_review.write, llm, data, covered)
        still = await (sb.table(BOT_TABLE).select("id").eq("id", msg_id)
                       .eq("status", "processing").execute())
        if not still.data:
            log(f"Análise completa: cancelada no app {msg_id}")
            return
        await sb.table(BOT_TABLE).insert({
            "chat_id": msg["chat_id"], "user_id": chat["user_id"], "role": "assistant",
            "content": text, "model": model,
        }).execute()
        save_review_numbers(msg["chat_id"], numbered)
        await sb.table(BOT_TABLE).update({
            "status": "done", "error_message": None, "updated_at": now_iso(),
        }).eq("id", msg_id).execute()
        log(f"Análise completa: pronta {msg_id} ({len(text)} caracteres)")
        await name_new_chat(sb, msg["chat_id"], llm,
                            [{"role": "user", "content": msg.get("content") or ""}], text)
    except Exception as e:  # noqa: BLE001 - reported on the message
        log(f"Erro (análise completa) {msg_id}: {e}")
        await sb.table(BOT_TABLE).update({
            "status": "error",
            "error_message": str(e)[:ERROR_TAIL_CHARS],
            "updated_at": now_iso(),
        }).eq("id", msg_id).eq("status", "processing").execute()
    finally:
        if srv is not None:
            await asyncio.to_thread(srv.stop)  # only if we started it


# --- Alexa (migration 063, C:\dev\AlexaCompras) ---
# The skill waits ALEXA_WAIT_SECONDS for the answer. A later one is read out
# the next time the skill opens (alexa_pending) or, with HA_ALEXA_WEBHOOK
# set, announced right away on the Echo it was asked on: Home Assistant's
# webhook automation gets {"text", "device", "echo"} and calls Alexa Media
# Player. ALEXA_ECHOS maps Alexa deviceIds to media_player entities (JSON);
# an unknown deviceId is logged so it can be added.
HA_ALEXA_WEBHOOK = os.environ.get("HA_ALEXA_WEBHOOK") or ""
# A bit more than the Lambda's WAIT_MS, so an answer is never said twice.
ALEXA_WAIT_SECONDS = float(os.environ.get("ALEXA_WAIT_SECONDS") or 8)
ALEXA_DEFAULT_ECHO = os.environ.get("ALEXA_DEFAULT_ECHO") or ""
try:
    ALEXA_ECHOS: dict = json.loads(os.environ.get("ALEXA_ECHOS") or "{}")
except ValueError:
    print("ALEXA_ECHOS não é um JSON válido; ignorado", flush=True)
    ALEXA_ECHOS = {}


def _post_json(url: str, body: dict, timeout: float = 10) -> None:
    import urllib.request
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as res:
        res.read()


async def alexa_announce_late(sb: AsyncClient, msg: dict, text: str) -> None:
    """An Alexa answer that took longer than the skill waits: announce it
    through Home Assistant, if set up. Never fails the answer."""
    if not HA_ALEXA_WEBHOOK:
        return
    try:
        asked = datetime.fromisoformat(msg["created_at"])
        if (datetime.now(timezone.utc) - asked).total_seconds() < ALEXA_WAIT_SECONDS:
            return  # the skill is still waiting and will say it
        res = await (sb.table("bot_chats").select("alexa_device")
                     .eq("id", msg["chat_id"]).execute())
        device = (res.data[0].get("alexa_device") if res.data else None) or ""
        echo = ALEXA_ECHOS.get(device) or ALEXA_DEFAULT_ECHO
        if device and device not in ALEXA_ECHOS:
            log(f"Alexa: Echo desconhecido {device}; adicione em ALEXA_ECHOS")
        await asyncio.to_thread(_post_json, HA_ALEXA_WEBHOOK,
                                {"text": text, "device": device, "echo": echo})
        # Said: the skill shouldn't read it again on the next open.
        await (sb.table("bot_chats").update({"alexa_spoken_at": now_iso()})
               .eq("id", msg["chat_id"]).execute())
        log(f"Alexa: resposta atrasada anunciada em {echo or 'Echo padrão do HA'}")
    except Exception as e:  # noqa: BLE001 - it's still in the app and in alexa_pending
        log(f"Alexa: não consegui anunciar a resposta ({e})")


async def name_new_chat(sb: AsyncClient, chat_id: str, llm, history: list[dict],
                        answer_text: str) -> None:
    """A chat still called "Assistente" gets a title from its first
    question and answer, by the model that answered (as ChatGPT and Claude
    name their chats). Never fails the answer, which is already saved."""
    try:
        res = await sb.table("bot_chats").select("title").eq("id", chat_id).execute()
        if not res.data or (res.data[0].get("title") or "").strip() != bot_chat.DEFAULT_TITLE:
            return
        question = next((m.get("content") or "" for m in history
                         if m.get("role") == "user" and (m.get("content") or "").strip()), "")
        if not question.strip():
            return
        title = await asyncio.to_thread(bot_chat.chat_title, llm, question, answer_text)
        if not title:
            return
        # Only if nobody renamed it meanwhile.
        await (sb.table("bot_chats").update({"title": title})
               .eq("id", chat_id).eq("title", bot_chat.DEFAULT_TITLE).execute())
        log(f"Chat: título \"{title}\"")
    except Exception as e:  # noqa: BLE001
        log(f"Chat: título não gerado ({e})")


# --- Messages the assistant sends on its own (briefing.py, migration 051) ---

BRIEFING_LATE_HOURS = 4   # PC was off at briefing time: still send up to this late
_proactive_warned = False


async def briefing_chat(sb: AsyncClient, user_id: str) -> dict:
    """The user's "Resumo do dia" chat, created the first time."""
    res = await (sb.table("bot_chats").select("id, user_id, tts_voice")
                 .eq("user_id", user_id).eq("kind", "briefing").limit(1).execute())
    if res.data:
        return res.data[0]
    latest = await (sb.table("bot_chats").select("tts_voice").eq("user_id", user_id)
                    .order("updated_at", desc=True).limit(1).execute())
    voice = latest.data[0].get("tts_voice") if latest.data else None
    row = {"user_id": user_id, "title": "Resumo do dia", "kind": "briefing",
           **({"tts_voice": voice} if voice else {})}
    res = await sb.table("bot_chats").insert(row).execute()
    return res.data[0]


async def post_assistant(sb: AsyncClient, chat: dict, text: str, model: str) -> None:
    """An assistant message nobody asked for, with Kokoro audio."""
    reply_id = str(uuid.uuid4())
    audio = await speak_reply(sb, text, chat, chat["id"], reply_id)
    await sb.table(BOT_TABLE).insert({
        "id": reply_id, "chat_id": chat["id"], "user_id": chat["user_id"],
        "role": "assistant", "content": text, "model": model, **audio,
    }).execute()


def _clock(value: str | None, now: datetime) -> datetime | None:
    try:
        h, m = (int(x) for x in (value or "").split(":"))
        return now.replace(hour=h, minute=m, second=0, microsecond=0)
    except ValueError:
        return None


async def run_proactive(sb: AsyncClient) -> None:
    """Morning briefing at each user's time (or at once for "Enviar agora"),
    and on Sundays the review of old todos right after it."""
    global _proactive_warned, _bot_last_used
    if bot_chat is None:
        return
    try:
        res = await (sb.table("profiles")
                     .select("id, briefing_time, weekly_review, briefing_now, "
                             "briefing_sent_on, review_sent_on")
                     .or_("briefing_time.not.is.null,briefing_now.eq.true").execute())
    except Exception as e:  # noqa: BLE001
        if not column_missing(e):
            raise
        if not _proactive_warned:
            _proactive_warned = True
            log("Resumo da manhã desligado: rode migrations/051_assistant_briefing.sql")
        return
    now = datetime.now().astimezone()
    today = now.date().isoformat()
    for p in res.data:
        at = _clock(p.get("briefing_time"), now)
        in_window = at is not None and at <= now < at + timedelta(hours=BRIEFING_LATE_HOURS)
        send = p.get("briefing_now") or (in_window and p.get("briefing_sent_on") != today)
        review = (p.get("weekly_review") and now.weekday() == 6 and in_window
                  and p.get("review_sent_on") != today)
        if not (send or review):
            continue
        # Mark first: a failure is logged, not retried every minute.
        await sb.table("profiles").update({
            "briefing_now": False,
            **({"briefing_sent_on": today} if send and not p.get("briefing_now") else {}),
            **({"review_sent_on": today} if review else {}),
        }).eq("id", p["id"]).execute()
        uid = p["id"]
        try:
            llm, name = await assistant_llm(await assistant_model(sb, uid))
            chat = await briefing_chat(sb, uid)
            if send:
                log(f"Resumo da manhã para {uid} ({name})...")
                text = await briefing.briefing_text(sb, uid, llm)
                await post_assistant(sb, chat, text, answered_by(llm, name))
            if review:
                log(f"Revisão semanal para {uid} ({name})...")
                text = await briefing.review_text(sb, uid, llm)
                if text:
                    await post_assistant(sb, chat, text, answered_by(llm, name))
            log("Resumo enviado")
        except Exception as e:  # noqa: BLE001 - next one tomorrow
            log(f"Erro no resumo de {uid}: {e}")
        finally:
            _bot_last_used = time.monotonic()


# --- Main loop ---


async def process_pending(sb: AsyncClient, client: anthropic.Anthropic) -> None:
    queued = await (
        sb.table(TABLE).select("id, audio_path, duration_seconds"
                               + (", language" if HAS_046 else ""))
        .eq("status", "queued").order("recorded_at").execute()
    )
    if queued.data:
        # WhisperX needs the GPU: drop a model kept warm for the chat.
        await stop_bot_server()
    for note in queued.data:
        await transcribe_note(sb, note)

    if AGENT_ENABLED:
        pending = await (
            # "*": target only exists after migration 065.
            sb.table(TABLE).select("*")
            .in_("agent_status", ["requested", "apply"]).order("updated_at").execute()
        )
        if pending.data:
            await run_agents(sb, pending.data)

    await process_bot_messages(sb)
    await code_chat.process(sb)
    await run_proactive(sb)
    await process_forecasts(sb)
    await process_tils(sb)
    await process_receipts(sb)

    for status_column in TASKS:
        requested = await (
            sb.table(TABLE).select("id, user_id, transcript, recorded_at")
            .eq(status_column, "requested").order("updated_at").execute()
        )
        for note in requested.data:
            await run_task(sb, client, status_column, note)

    try:
        replies = await (
            sb.table(JOB_TABLE).select("id, user_id, channel, message, job_description, instructions")
            .eq("status", "requested").order("updated_at").execute()
        )
    except Exception as e:  # noqa: BLE001
        if not table_missing(e):
            raise
        # Migration 045 not run yet: skip recruiter replies, keep the rest.
        warn_job_table_missing()
        return
    for row in replies.data:
        await job_reply_task(sb, client, row)


_job_table_warned = False


def table_missing(e: Exception) -> bool:
    return "PGRST205" in str(e) or "Could not find the table" in str(e)


def warn_job_table_missing() -> None:
    global _job_table_warned
    if not _job_table_warned:
        _job_table_warned = True
        log(f"Tabela {JOB_TABLE} não existe: respostas a recrutador desligadas "
            "(rode migrations/045_job_replies.sql; não precisa reiniciar)")


async def reset_interrupted(sb: AsyncClient) -> None:
    """A previous run died mid-job; this is the only worker, so requeue."""
    await sb.table(TABLE).update({"status": "queued"}).eq("status", "processing").execute()
    for status_column in TASKS:
        await sb.table(TABLE).update({status_column: "requested"}).eq(
            status_column, "processing").execute()
    # Interrupted assistant: a full run had no actions yet; otherwise it was
    # applying the app's confirmations.
    if HAS_046:
        await sb.table(TABLE).update({"agent_status": "requested"}).eq(
            "agent_status", "processing").is_("agent_actions", "null").execute()
        await sb.table(TABLE).update({"agent_status": "apply"}).eq(
            "agent_status", "processing").not_.is_("agent_actions", "null").execute()
    try:
        await sb.table(JOB_TABLE).update({"status": "requested"}).eq(
            "status", "processing").execute()
    except Exception as e:  # noqa: BLE001
        if not table_missing(e):
            raise
        warn_job_table_missing()
    try:
        await code_chat.reset(sb)
    except Exception as e:  # noqa: BLE001
        log(f"Código: não consegui limpar jobs interrompidos ({e})")
    for table in (BOT_TABLE, FORECAST_TABLE, TIL_TABLE):
        try:
            await sb.table(table).update({"status": "requested"}).eq(
                "status", "processing").execute()
        except Exception as e:  # noqa: BLE001
            if not table_missing(e):
                raise
    # Before migration 058 'requested' isn't allowed (and the app still
    # processes receipts itself): leave those rows alone.
    global _receipt_status_warned
    try:
        await sb.table(RECEIPT_TABLE).update({"status": "requested"}).eq(
            "status", "processing").execute()
    except Exception as e:  # noqa: BLE001
        if not _receipt_status_warned:
            _receipt_status_warned = True
            log(f"Cupons pelo PC desligados até rodar migrations/058_receipt_jobs_worker.sql ({e})")


# Columns from migrations/046 (language, agent_*). Until it is run the worker
# keeps working as before: Portuguese only, no assistant.
HAS_046 = True


# Migration 057: bot_messages.archived_at and worker_heartbeats.
HAS_057 = True
# Migration 059: bot_messages.image_paths, receipt_jobs.bot_chat_id.
HAS_059 = True
HEARTBEAT_TABLE = "worker_heartbeats"
HEARTBEAT_NAME = os.environ.get("HEARTBEAT_NAME") or "pc"
HEARTBEAT_SECONDS = int(os.environ.get("HEARTBEAT_SECONDS") or 30)


async def heartbeat(sb: AsyncClient) -> None:
    """Stamps worker_heartbeats every HEARTBEAT_SECONDS so the app can show
    whether the PC is online. Runs beside the main loop: the slow work
    (models, WhisperX) is in threads, so this keeps ticking during it."""
    warned = False
    while True:
        try:
            await sb.table(HEARTBEAT_TABLE).upsert({
                "name": HEARTBEAT_NAME,
                "last_seen": now_iso(),
                "info": {"model_loaded": _bot_server is not None},
            }).execute()
        except Exception as e:  # noqa: BLE001 - offline or 057 not run; try again later
            if table_missing(e):
                if not warned:
                    warned = True
                    log(f"Tabela {HEARTBEAT_TABLE} não existe: o app não vai saber se o PC "
                        "está online (rode migrations/057_message_archive_and_heartbeat.sql)")
            else:
                log(f"Heartbeat falhou: {e}")
        await asyncio.sleep(HEARTBEAT_SECONDS)


async def check_schema(sb: AsyncClient) -> None:
    global HAS_046, AGENT_ENABLED
    try:
        await sb.table(TABLE).select("language, agent_status").limit(1).execute()
    except Exception as e:  # noqa: BLE001 - missing column, or offline at boot
        if "does not exist" in str(e) or "42703" in str(e):
            HAS_046, AGENT_ENABLED = False, False
            log("Migração 046 não aplicada: sem idioma por nota e sem assistente "
                "(rode migrations/046_voice_notes_language_agent.sql)")


async def main() -> None:
    if not SUPABASE_KEY:
        sys.exit("SUPABASE_SERVICE_ROLE_KEY não definida - copie .env.example para .env")
    sb = await acreate_client(SUPABASE_URL, SUPABASE_KEY)
    await check_schema(sb)
    client = anthropic.Anthropic()
    global _claude_client
    _claude_client = client
    wake = asyncio.Event()
    loop = asyncio.get_running_loop()
    heartbeat_task = asyncio.create_task(heartbeat(sb))  # noqa: F841 - lives with the loop

    def on_change(_payload) -> None:
        loop.call_soon_threadsafe(wake.set)

    try:
        await code_chat.setup(sb, log, transcribe_bot_audio, wake.set)
    except Exception as e:  # noqa: BLE001 - offline at boot: stays off until restart
        log(f"Claude Code pelo app desligado ({e})")

    # Realtime only for tables that exist (053, 056 may not be run yet); a
    # missing one is still polled and picked up once its migration runs.
    forecast_tables = []
    for table in (FORECAST_TABLE, TIL_TABLE, RECEIPT_TABLE):
        try:
            await sb.table(table).select("id").limit(1).execute()
            forecast_tables.append(table)
        except Exception:  # noqa: BLE001
            pass
    try:
        channel = sb.channel("voice-notes-worker")
        for table in forecast_tables:
            channel = channel.on_postgres_changes(
                RealtimePostgresChangesListenEvent.All, on_change,
                table=table, schema="public")
        channel = channel.on_postgres_changes(
            RealtimePostgresChangesListenEvent.All, on_change,
            table=TABLE, schema="public",
        ).on_postgres_changes(
            RealtimePostgresChangesListenEvent.All, on_change,
            table=JOB_TABLE, schema="public",
        ).on_postgres_changes(
            RealtimePostgresChangesListenEvent.Insert, on_change,
            table=BOT_TABLE, schema="public",
        ).on_postgres_changes(
            RealtimePostgresChangesListenEvent.Update, on_change,
            table=BOT_TABLE, schema="public",
        )
        await channel.subscribe()
        log("Realtime conectado")
    except Exception as e:  # noqa: BLE001 - polling still works without it
        log(f"Realtime indisponível ({e}); usando só polling a cada {POLL_SECONDS}s")

    log(f"Aguardando notas de voz (whisper {WHISPER_MODEL}; modelo: o escolhido no app, "
        f"padrão {bot_chat.BOT_MODEL if bot_chat else '-'}, Claude = {CLAUDE_MODEL}"
        + ("" if AGENT_ENABLED else "; assistente das notas desligado") + ")")
    needs_reset = True
    while True:
        wake.clear()
        try:
            # Inside the try: at boot the network may not be up yet.
            if needs_reset:
                await reset_interrupted(sb)
                needs_reset = False
                try:
                    await code_chat.announce_restart(sb)
                except Exception as e:  # noqa: BLE001 - only a courtesy message
                    log(f"Código: não consegui avisar que o worker voltou ({e})")
            await process_pending(sb, client)
        except Exception as e:  # noqa: BLE001 - offline etc.; retry next round
            log(f"Erro consultando a fila: {e}")
        # Asked from the app (code_chat.op_restart). Here nothing is running:
        # the queues above are awaited and the code chat's task is done.
        if code_chat.restart_ready() and not _audio_tasks:
            log("Reiniciando a pedido do app")
            try:
                await stop_bot_server()
            except Exception as e:  # noqa: BLE001 - restart anyway
                log(f"Não consegui fechar o modelo local: {e}")
            # Not sys.exit: a library task that ignores cancellation could
            # keep the loop from closing, with nobody at the PC to notice.
            sys.stdout.flush()
            os._exit(code_chat.RESTART_EXIT_CODE)
        left = bot_idle_left()
        if left is not None and left <= 0:
            await stop_bot_server()
            left = None
        try:
            await asyncio.wait_for(
                wake.wait(), POLL_SECONDS if left is None else min(POLL_SECONDS, left + 1))
        except asyncio.TimeoutError:
            pass


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
