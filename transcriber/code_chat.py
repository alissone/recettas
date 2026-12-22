"""Claude Code from the app's chat (migration 062).

A bot chat of kind 'code' is answered here instead of by the assistant:
each message runs `claude -p` (Claude Code, headless) in the Recettas
repo, resuming the chat's session, and the reply is one assistant message
that is updated while Claude works (text, plus one line per tool it uses),
so the phone sees it grow.

What Claude may do on its own: read and edit files, and run the commands
in ALLOWED_TOOLS (analyze, test, git status/diff...). Anything else is
refused by Claude Code (-p never asks) and Claude says so in the reply.

The chat's buttons are user messages with a JSON op in `context`, run by
this module, never by Claude: commit (+ push), deploy the web app, roll
the web app back to an earlier Firebase Hosting version and restart the
worker (run.bat starts it again).

Only one job at a time (they share the working tree): a message that comes
in while another runs waits as 'requested'.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from datetime import datetime
from pathlib import Path
from typing import Awaitable, Callable

REPO = Path(os.environ.get("CODE_REPO") or Path(__file__).resolve().parent.parent)
EMAIL = (os.environ.get("CODE_CHAT_EMAIL") or "").strip().lower()
CLAUDE = shutil.which("claude")
FIREBASE = shutil.which("firebase")
GIT = shutil.which("git") or "git"
TABLE = "bot_messages"
MODEL_LABEL = "claude-code"
# Model for Claude Code itself; empty = its default.
CODE_MODEL = os.environ.get("CODE_MODEL") or ""
JOB_TIMEOUT = int(os.environ.get("CODE_TIMEOUT_SECONDS") or 30 * 60)
UPDATE_EVERY = 1.5        # seconds between edits of the streaming reply
CANCEL_CHECK_EVERY = 3.0  # seconds between looks at the question's status
OUTPUT_TAIL = 1500        # characters of a failed command's output shown

ALLOWED_TOOLS = [
    "Read", "Edit", "MultiEdit", "Write", "Glob", "Grep", "NotebookEdit",
    "TodoWrite", "WebSearch", "WebFetch",
    "Bash(flutter analyze:*)", "Bash(flutter test:*)", "Bash(flutter pub get:*)",
    "Bash(dart analyze:*)", "Bash(dart format:*)", "Bash(dart fix:*)",
    "Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)", "Bash(git show:*)",
    "Bash(ls:*)", "Bash(python -m py_compile:*)", "Bash(cargo check:*)",
]
DISALLOWED_TOOLS = ["Bash(git commit:*)", "Bash(git push:*)", "Bash(git reset:*)",
                    "Bash(firebase:*)"]

SYSTEM_PROMPT = """\
You are being driven from a chat inside the Recettas app, usually on the
user's phone. Replies are read on a small screen: keep them short, use the
user's language (usually Portuguese), and say plainly what you changed.
You run unattended: you can read and edit files and run only analyze,
test, format and read-only git commands. If a command is refused, say what
you wanted to run instead of retrying it. Never commit, push or deploy:
the chat has buttons for that, which the user presses after reading your
reply. After changing Dart code, run `flutter analyze` on the changed files.
"""

LogFn = Callable[[str], None]
TranscribeFn = Callable[[object, dict, dict], Awaitable[str]]

_log: LogFn = print
_transcribe: TranscribeFn | None = None
_wake: Callable[[], None] = lambda: None
_task: asyncio.Task | None = None
_user_id: str | None = None
_enabled = False
_last_live_check = 0.0
LIVE_CHECK_EVERY = 10 * 60
# Exit code that tells run.bat to start the worker again right away.
RESTART_EXIT_CODE = 75
# Which chat asked for the restart, so the new process can say it is back.
RESTART_NOTE = Path(tempfile.gettempdir()) / "recettas_worker_restart.json"
_restart = False


def _site() -> str:
    try:
        rc = json.loads((REPO / ".firebaserc").read_text(encoding="utf-8"))
        return rc["projects"]["default"]
    except Exception:  # noqa: BLE001
        return "recettas-chat"


SITE = _site()


def now_iso() -> str:
    return datetime.now().astimezone().isoformat()


async def setup(sb, log: LogFn, transcribe: TranscribeFn, wake: Callable[[], None]) -> None:
    """Called once by worker.main: resolves CODE_CHAT_EMAIL and writes it
    into code_access, so the app shows the button to that user only."""
    global _log, _transcribe, _wake, _user_id, _enabled
    _log, _transcribe, _wake = log, transcribe, wake
    if not EMAIL:
        log("Claude Code pelo app desligado (defina CODE_CHAT_EMAIL no .env)")
        return
    if not CLAUDE:
        log("Claude Code pelo app desligado: 'claude' não está no PATH")
        return
    try:
        res = await sb.table("profiles").select("id").ilike("email", EMAIL).limit(1).execute()
        if not res.data:
            log(f"Claude Code pelo app desligado: nenhum perfil com o e-mail de CODE_CHAT_EMAIL")
            return
        _user_id = res.data[0]["id"]
        await sb.table("code_access").upsert({"user_id": _user_id}).execute()
        await sb.table("code_access").delete().neq("user_id", _user_id).execute()
    except Exception as e:  # noqa: BLE001
        log(f"Claude Code pelo app desligado até rodar migrations/062_code_chat.sql ({e})")
        return
    _enabled = True
    log(f"Claude Code pelo app ligado (repo {REPO}, site {SITE})")


async def reset(sb) -> None:
    """After a crash: a half-done Claude run or op is not started again
    on its own (it may have edited files or pushed already)."""
    if not _enabled:
        return
    res = await (
        sb.table(TABLE).select("id, bot_chats!inner(kind)")
        .eq("role", "user").eq("status", "processing").eq("bot_chats.kind", "code")
        .execute()
    )
    for row in res.data:
        await sb.table(TABLE).update({
            "status": "error", "updated_at": now_iso(),
            "error_message": "O PC reiniciou no meio; veja o que ficou feito e tente de novo",
        }).eq("id", row["id"]).execute()


def busy() -> bool:
    return _task is not None and not _task.done()


def restart_ready() -> bool:
    """A restart was asked for and its reply is already saved."""
    return _restart and not busy()


async def process(sb) -> None:
    """Starts the oldest waiting code message, if nothing else is running."""
    global _task, _last_live_check
    if not _enabled or _restart:
        return
    if not busy() and time.monotonic() - _last_live_check > LIVE_CHECK_EVERY:
        _last_live_check = time.monotonic()
        try:
            await note_live_version(sb)
        except Exception as e:  # noqa: BLE001
            _log(f"Código: versão no ar indisponível ({e})")
    if busy():
        return
    res = await (
        sb.table(TABLE)
        .select("id, chat_id, user_id, created_at, content, context, audio_path, "
                "bot_chats!inner(kind, claude_session, stt_engine, stt_language, user_id)")
        .eq("role", "user").eq("status", "requested").eq("bot_chats.kind", "code")
        .order("created_at").limit(1).execute()
    )
    if not res.data:
        return
    msg = res.data[0]
    claimed = await (
        sb.table(TABLE).update({"status": "processing", "updated_at": now_iso()})
        .eq("id", msg["id"]).eq("status", "requested").execute()
    )
    if not claimed.data:
        return
    _task = asyncio.create_task(_run(sb, msg))
    _task.add_done_callback(lambda _t: _wake())


async def _run(sb, msg: dict) -> None:
    chat = msg.pop("bot_chats")
    reply = Reply(sb, msg)
    try:
        if chat.get("user_id") != _user_id:
            raise RuntimeError("Sem acesso ao Claude Code (só o dono do PC)")
        op = _op(msg.get("context"))
        if op:
            _log(f"Código: {op.get('op')} ({msg['id']})")
            await run_op(sb, reply, op)
        else:
            prompt = (msg.get("content") or "").strip()
            if not prompt and msg.get("audio_path") and _transcribe:
                prompt = (await _transcribe(sb, msg, chat)).strip()
                await sb.table(TABLE).update({"content": prompt}).eq("id", msg["id"]).execute()
            if not prompt:
                raise RuntimeError("Mensagem vazia")
            _log(f"Código: Claude Code com {msg['id']}...")
            await run_claude(sb, reply, msg, chat, prompt)
        await reply.finish()
        await sb.table(TABLE).update({
            "status": "done", "error_message": None, "updated_at": now_iso(),
        }).eq("id", msg["id"]).eq("status", "processing").execute()
        _log(f"Código: pronto {msg['id']}")
    except Cancelled:
        reply.add_text("_(cancelado)_")
        await reply.finish()
        _log(f"Código: cancelado {msg['id']}")
    except Exception as e:  # noqa: BLE001 - reported on the message
        _log(f"Código: erro {msg['id']}: {e}")
        if reply.started:
            await reply.finish()
        await sb.table(TABLE).update({
            "status": "error", "error_message": str(e)[:OUTPUT_TAIL],
            "updated_at": now_iso(),
        }).eq("id", msg["id"]).eq("status", "processing").execute()


def _op(context: str | None) -> dict | None:
    if not context:
        return None
    try:
        data = json.loads(context)
    except ValueError:
        return None
    return data if isinstance(data, dict) and data.get("op") else None


class Cancelled(Exception):
    pass


class Reply:
    """The one assistant message that grows while a job runs."""

    def __init__(self, sb, msg: dict):
        self.sb = sb
        self.msg = msg
        self.id = str(uuid.uuid4())
        self.parts: list[tuple[str, str]] = []   # ("text"|"tool", text)
        self.started = False
        self._sent = ""
        self._last = 0.0

    def add_text(self, text: str) -> None:
        if text.strip():
            self.parts.append(("text", text.strip()))

    def add_tool(self, line: str) -> None:
        self.parts.append(("tool", line))

    def content(self) -> str:
        out: list[str] = []
        tools: list[str] = []
        for kind, text in self.parts:
            if kind == "tool":
                tools.append(text)
                continue
            if tools:
                out.append("  \n".join(tools))
                tools = []
            out.append(text)
        if tools:
            out.append("  \n".join(tools))
        return "\n\n".join(out)

    async def flush(self, force: bool = False) -> None:
        text = self.content()
        if not text or text == self._sent:
            return
        if not force and time.monotonic() - self._last < UPDATE_EVERY:
            return
        self._last = time.monotonic()
        if not self.started:
            await self.sb.table(TABLE).insert({
                "id": self.id, "chat_id": self.msg["chat_id"],
                "user_id": self.msg["user_id"], "role": "assistant",
                "content": text, "model": MODEL_LABEL,
            }).execute()
            self.started = True
        else:
            await self.sb.table(TABLE).update({
                "content": text, "updated_at": now_iso(),
            }).eq("id", self.id).execute()
            # The insert trigger only saw the first words, and stamped the
            # chat with when the reply started; the inbox sorts by the
            # latest activity, so keep moving it along with the reply.
            now = now_iso()
            await self.sb.table("bot_chats").update({
                "last_message": text[-300:], "last_message_at": now,
                "updated_at": now,
            }).eq("id", self.msg["chat_id"]).execute()
        self._sent = text

    async def finish(self) -> None:
        if not self.parts:
            self.add_text("_(sem resposta)_")
        await self.flush(force=True)

    async def check_cancelled(self) -> None:
        res = await self.sb.table(TABLE).select("status").eq("id", self.msg["id"]).execute()
        if not res.data or res.data[0].get("status") != "processing":
            raise Cancelled()


# --- Claude Code ---

def _short_path(path: str) -> str:
    try:
        return Path(path).resolve().relative_to(REPO.resolve()).as_posix()
    except (ValueError, OSError):
        return Path(path).name or path


def tool_line(name: str, args: dict) -> str:
    if name in ("Edit", "MultiEdit", "Write", "NotebookEdit"):
        return f"✏️ `{_short_path(args.get('file_path') or args.get('notebook_path') or '')}`"
    if name == "Read":
        return f"📖 `{_short_path(args.get('file_path') or '')}`"
    if name == "Bash":
        cmd = (args.get("command") or "").strip().splitlines()[0][:80]
        return f"▶️ `{cmd}`"
    if name in ("Grep", "Glob"):
        return f"🔍 `{(args.get('pattern') or '')[:60]}`"
    if name in ("WebSearch", "WebFetch"):
        return f"🌐 {(args.get('query') or args.get('url') or '')[:80]}"
    if name == "TodoWrite":
        return "📋 plano atualizado"
    return f"🔧 {name}"


def claude_env() -> dict:
    """Without the worker's ANTHROPIC_API_KEY (from .env), so Claude Code
    uses the PC's own login (`claude` signed in) and not API billing."""
    return {k: v for k, v in os.environ.items() if k != "ANTHROPIC_API_KEY"}


def _kill(proc: asyncio.subprocess.Process) -> None:
    if proc.returncode is not None:
        return
    if sys.platform == "win32":
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)],
                       capture_output=True)
    else:
        proc.kill()


async def run_claude(sb, reply: Reply, msg: dict, chat: dict, prompt: str) -> None:
    session = chat.get("claude_session")
    result = await _claude_once(sb, reply, msg, prompt, session)
    if result is None and session:
        # The session is gone (cleared on the PC, other machine): start over.
        _log("Código: sessão anterior não encontrada, começando outra")
        result = await _claude_once(sb, reply, msg, prompt, None)
    if result is None:
        raise RuntimeError("Claude Code não respondeu")
    changed = await _changed_files()
    if changed:
        n = len(changed)
        reply.add_text(f"_📝 {n} arquivo{'s' if n > 1 else ''} com mudanças sem commit_")


async def _claude_once(sb, reply: Reply, msg: dict, prompt: str,
                       session: str | None) -> dict | None:
    args = [CLAUDE, "-p", "--output-format", "stream-json", "--verbose",
            "--permission-mode", "acceptEdits",
            "--allowedTools", *ALLOWED_TOOLS,
            "--disallowedTools", *DISALLOWED_TOOLS,
            "--append-system-prompt", SYSTEM_PROMPT]
    if CODE_MODEL:
        args += ["--model", CODE_MODEL]
    if session:
        args += ["--resume", session]
    proc = await asyncio.create_subprocess_exec(
        *args, cwd=REPO, stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        limit=16 * 1024 * 1024, env=claude_env())
    proc.stdin.write(prompt.encode("utf-8"))
    await proc.stdin.drain()
    proc.stdin.close()
    result: dict | None = None
    got_init = False
    started = time.monotonic()
    last_check = time.monotonic()
    try:
        while True:
            try:
                line = await asyncio.wait_for(proc.stdout.readline(), CANCEL_CHECK_EVERY)
            except asyncio.TimeoutError:
                line = None
            if time.monotonic() - last_check >= CANCEL_CHECK_EVERY:
                last_check = time.monotonic()
                await reply.check_cancelled()
                await reply.flush()
            if time.monotonic() - started > JOB_TIMEOUT:
                raise RuntimeError(f"Claude Code passou de {JOB_TIMEOUT // 60} min")
            if line is None:
                continue
            if not line:
                break
            try:
                event = json.loads(line)
            except ValueError:
                continue
            kind = event.get("type")
            if kind == "system" and event.get("subtype") == "init":
                got_init = True
                sid = event.get("session_id")
                if sid and sid != session:
                    await sb.table("bot_chats").update({"claude_session": sid}).eq(
                        "id", msg["chat_id"]).execute()
            elif kind == "assistant":
                for block in event.get("message", {}).get("content", []):
                    if block.get("type") == "text":
                        reply.add_text(block.get("text") or "")
                    elif block.get("type") == "tool_use":
                        reply.add_tool(tool_line(block.get("name", ""), block.get("input") or {}))
                await reply.flush()
            elif kind == "result":
                result = event
                if event.get("is_error") and not reply.parts:
                    reply.add_text(str(event.get("result") or "Erro no Claude Code"))
                cost = event.get("total_cost_usd")
                _log(f"Código: {event.get('num_turns')} turnos"
                     + (f", US$ {cost:.3f}" if isinstance(cost, (int, float)) else ""))
        await proc.wait()
    finally:
        _kill(proc)
    if result is None:
        if session and not got_init:
            return None   # --resume failed before the session started
        err = (await proc.stderr.read()).decode("utf-8", "replace").strip()
        raise RuntimeError(err[-OUTPUT_TAIL:] or f"claude saiu com código {proc.returncode}")
    return result


# --- Ops: commit, deploy, rollback, restart ---

async def run_cmd(args: list[str], timeout: float = 20 * 60,
                  reply: Reply | None = None) -> tuple[int, str]:
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0"}
    proc = await asyncio.create_subprocess_exec(
        *args, cwd=REPO, stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT, env=env)
    reader = asyncio.ensure_future(proc.stdout.read())
    started = time.monotonic()
    try:
        while not reader.done():
            await asyncio.wait({reader}, timeout=CANCEL_CHECK_EVERY)
            if reply is not None:
                await reply.check_cancelled()
            if time.monotonic() - started > timeout:
                raise RuntimeError(f"`{Path(args[0]).stem}` passou de {int(timeout // 60)} min")
        await proc.wait()
    finally:
        _kill(proc)
        if not reader.done():
            reader.cancel()
    out = reader.result().decode("utf-8", "replace") if reader.done() and not reader.cancelled() else ""
    return proc.returncode or 0, out


def _tail(out: str) -> str:
    out = re.sub(r"\x1b\[[0-9;]*m", "", out).strip()
    return out[-OUTPUT_TAIL:]


async def _git(*args: str) -> str:
    code, out = await run_cmd([GIT, *args], timeout=120)
    if code != 0:
        raise RuntimeError(f"git {args[0]} falhou:\n{_tail(out)}")
    return out.strip()


async def _changed_files() -> list[str]:
    try:
        out = await _git("status", "--porcelain")
    except Exception:  # noqa: BLE001
        return []
    return [l for l in out.splitlines() if l.strip()]


async def run_op(sb, reply: Reply, op: dict) -> None:
    kind = op.get("op")
    if kind == "commit":
        await op_commit(reply, (op.get("message") or "").strip())
    elif kind == "deploy":
        await op_deploy(sb, reply)
    elif kind == "rollback":
        await op_rollback(sb, reply, str(op.get("version") or ""))
    elif kind == "restart":
        await op_restart(reply)
    else:
        raise RuntimeError(f"Ação desconhecida: {kind}")


async def op_restart(reply: Reply) -> None:
    """Checks that the code on disk still starts, then asks worker.main to
    exit with RESTART_EXIT_CODE once nothing else is running."""
    global _restart
    if not os.environ.get("WORKER_SUPERVISED"):
        raise RuntimeError("O worker não foi aberto pelo run.bat novo, então não voltaria "
                           "sozinho. Feche a janela dele no PC e abra o run.bat uma vez.")
    reply.add_tool("🔎 conferindo se o código do worker abre...")
    await reply.flush(force=True)
    here = Path(__file__).resolve().parent
    # worker.py survives a broken optional module by turning it off, so
    # importing it isn't enough: compile every file too.
    for path in sorted(here.glob("*.py")):
        try:
            compile(path.read_bytes(), str(path), "exec")
        except (SyntaxError, ValueError) as e:
            raise RuntimeError(f"Não reiniciei: erro em {path.name}: {e}") from e
    code, out = await run_cmd(
        [sys.executable, "-c",
         "import sys; sys.path.insert(0, sys.argv[1]); import worker", str(here)],
        timeout=180, reply=reply)
    if code != 0:
        raise RuntimeError(f"Não reiniciei: o worker novo não abre.\n{_tail(out)}")
    await reply.check_cancelled()
    RESTART_NOTE.write_text(json.dumps({
        "chat_id": reply.msg["chat_id"], "user_id": reply.msg["user_id"],
    }), encoding="utf-8")
    _restart = True
    reply.add_text("🔄 Reiniciando o worker assim que terminar o que estiver em andamento. "
                   "Aviso aqui quando voltar.")


async def announce_restart(sb) -> None:
    """After a restart asked from a chat: says in that chat it is back."""
    if not RESTART_NOTE.exists():
        return
    try:
        note = json.loads(RESTART_NOTE.read_text(encoding="utf-8"))
        msg = {"chat_id": note["chat_id"], "user_id": note["user_id"]}
    except (ValueError, KeyError, TypeError):
        RESTART_NOTE.unlink(missing_ok=True)
        return
    reply = Reply(sb, msg)
    reply.add_text("✅ Worker de volta, com o código atual.")
    await reply.finish()
    RESTART_NOTE.unlink(missing_ok=True)


async def auto_commit_message() -> str:
    stat = await _git("diff", "HEAD", "--stat")
    diff = (await _git("diff", "HEAD"))[:30000]
    untracked = await _git("ls-files", "--others", "--exclude-standard")
    recent = await _git("log", "-8", "--format=%s")
    prompt = (
        "Write a git commit message for these changes. One line, under 72 "
        "characters, no trailing period, in the same style as these recent "
        f"subjects:\n{recent}\n\nReply with the message only.\n\n"
        f"## diff --stat\n{stat}\n\n## new files\n{untracked}\n\n## diff\n{diff}"
    )
    proc = await asyncio.create_subprocess_exec(
        CLAUDE, "-p", "--tools", "", "--model", "haiku", cwd=REPO,
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE, env=claude_env())
    out, err = await asyncio.wait_for(proc.communicate(prompt.encode("utf-8")), 180)
    text = out.decode("utf-8", "replace").strip().strip("`\"' ").splitlines()
    if proc.returncode != 0 or not text:
        raise RuntimeError("Não consegui gerar a mensagem do commit: "
                           + _tail(err.decode("utf-8", "replace")))
    return text[0].strip()[:100]


async def op_commit(reply: Reply, message: str) -> None:
    changed = await _changed_files()
    if not changed:
        reply.add_text("Nada para commitar: não há mudanças.")
        return
    if not message:
        reply.add_tool("✍️ escrevendo a mensagem do commit...")
        await reply.flush(force=True)
        message = await auto_commit_message()
    await _git("add", "-A")
    await _git("commit", "-m", message)
    sha = await _git("rev-parse", "--short", "HEAD")
    branch = await _git("rev-parse", "--abbrev-ref", "HEAD")
    n = len(changed)
    reply.add_text(f"✅ Commit `{sha}` em `{branch}` ({n} arquivo{'s' if n > 1 else ''}):\n"
                   f"> {message}")
    await reply.flush(force=True)
    code, out = await run_cmd([GIT, "push", "origin", branch], timeout=300, reply=reply)
    if code != 0:
        reply.add_text(f"⚠️ O commit ficou só no PC: o push falhou.\n```\n{_tail(out)}\n```")
        return
    reply.add_text(f"⬆️ Enviado para `origin/{branch}`.")


async def live_version() -> tuple[str, str | None]:
    """The version id on the live channel and when it was released."""
    code, out = await run_cmd([FIREBASE, "hosting:channel:list", "--json",
                               "--non-interactive"], timeout=120)
    if code != 0:
        raise RuntimeError(f"firebase hosting:channel:list falhou:\n{_tail(out)}")
    data = json.loads(out[out.index("{"):])
    for ch in data["result"]["channels"]:
        if ch["name"].endswith("/channels/live"):
            release = ch.get("release") or {}
            name = (release.get("version") or {}).get("name") or ""
            return name.rsplit("/", 1)[-1], release.get("releaseTime")
    raise RuntimeError("canal live não encontrado")


async def _newest_deploy(sb) -> dict | None:
    res = await (sb.table("web_deploys").select("version").order("deployed_at", desc=True)
                 .limit(1).execute())
    return res.data[0] if res.data else None


async def note_live_version(sb) -> None:
    """Records a deploy made outside the app (devdash), so the rollback list
    knows about it."""
    if not FIREBASE:
        return
    version, released = await live_version()
    newest = await _newest_deploy(sb)
    if version and (newest is None or newest["version"] != version):
        await sb.table("web_deploys").insert({
            "version": version, "source": "outside",
            **({"deployed_at": released} if released else {}),
        }).execute()
        _log(f"Código: versão no ar {version} (deploy feito fora do app)")


async def op_deploy(sb, reply: Reply) -> None:
    if not FIREBASE:
        raise RuntimeError("firebase não está no PATH do PC")
    try:
        await note_live_version(sb)   # keep the version being replaced
    except Exception as e:  # noqa: BLE001
        _log(f"Código: versão no ar indisponível ({e})")
    dirty = bool(await _changed_files())
    sha = await _git("rev-parse", "--short", "HEAD")
    subject = await _git("log", "-1", "--format=%s")
    reply.add_tool("🏗️ `scripts/build_web.py` (flutter build web)...")
    await reply.flush(force=True)
    code, out = await run_cmd([sys.executable, "scripts/build_web.py"], reply=reply)
    if code != 0:
        raise RuntimeError(f"Build falhou:\n{_tail(out)}")
    reply.add_tool("🚀 `firebase deploy --only hosting`...")
    await reply.flush(force=True)
    code, out = await run_cmd([FIREBASE, "deploy", "--only", "hosting",
                               "--non-interactive"], reply=reply)
    if code != 0:
        raise RuntimeError(f"Deploy falhou:\n{_tail(out)}")
    version, _ = await live_version()
    await sb.table("web_deploys").insert({
        "version": version, "source": "app", "commit_sha": sha,
        "commit_subject": subject, "dirty": dirty,
    }).execute()
    reply.add_text(f"✅ Site publicado (versão `{version}`), do commit `{sha}` — {subject}"
                   + (" + mudanças sem commit." if dirty else "."))


async def op_rollback(sb, reply: Reply, version: str) -> None:
    if not FIREBASE:
        raise RuntimeError("firebase não está no PATH do PC")
    if not re.fullmatch(r"[A-Za-z0-9_-]+", version):
        raise RuntimeError("Versão inválida")
    prev = await (sb.table("web_deploys").select("commit_sha, commit_subject")
                  .eq("version", version).not_.is_("commit_sha", "null")
                  .order("deployed_at", desc=True).limit(1).execute())
    reply.add_tool(f"⏪ `firebase hosting:clone {SITE}@{version} {SITE}:live`...")
    await reply.flush(force=True)
    code, out = await run_cmd([FIREBASE, "hosting:clone", f"{SITE}@{version}",
                               f"{SITE}:live", "--non-interactive"], timeout=300, reply=reply)
    if code != 0:
        raise RuntimeError(f"Rollback falhou:\n{_tail(out)}")
    row = prev.data[0] if prev.data else {}
    await sb.table("web_deploys").insert({
        "version": version, "source": "rollback",
        "commit_sha": row.get("commit_sha"), "commit_subject": row.get("commit_subject"),
    }).execute()
    reply.add_text(f"✅ O site voltou para a versão `{version}`"
                   + (f" (commit `{row['commit_sha']}` — {row.get('commit_subject')})."
                      if row.get("commit_sha") else "."))
