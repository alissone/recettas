"""Chats with the local assistant (Chat tab -> robot button in the app).

The app stores each chat in public.bot_chats / public.bot_messages
(migrations/047_bot_chats.sql). A user message arrives with status
'requested'; worker.py claims it, this module builds the prompt from the
chat's history and asks the local model (C:\\dev\\locallama, same as
agent.py), and the worker saves the reply as a role='assistant' message.

A message may carry `context`: data the app attached that the user doesn't
see in the bubble, e.g. their todo list in the app's order for "Resumir meus
afazeres". It is sent to the model right before the message text.

The model stays loaded for BOT_IDLE_SECONDS after the last answer, so a
conversation doesn't wait for a model load on every message; worker.py
unloads it before WhisperX needs the GPU.

Dry run, no database:

    .venv\\Scripts\\python.exe bot_chat.py "qual a capital da Austrália?"
"""
from __future__ import annotations

import json
import os
import sys
from datetime import datetime
from typing import Callable

import agent
import bot_tools
from locallm import LocalLLM

# Default model, and the fallback when the chat's own choice won't start.
BOT_MODEL = os.environ.get("BOT_MODEL") or agent.AGENT_MODEL
# What the app can pick per chat (bot_chats.model, migration 049); must
# match lib/models/bot_chat.dart and C:\dev\locallama\locallm.py MODELS.
BOT_MODELS = ["qwen3.5-9b", "gemma4-12b", "qwen3.6-35b-a3b", "qwen3.8-27b",
              "qwen3.8-flash-next"]
BOT_CTX = int(os.environ.get("BOT_CTX") or 16384)
# "", "low", "medium", "high": thinking answers better but takes longer.
BOT_THINK = os.environ.get("BOT_THINK") or ""
BOT_IDLE_SECONDS = int(os.environ.get("BOT_IDLE_SECONDS") or 300)
BOT_MAX_TOKENS = int(os.environ.get("BOT_MAX_TOKENS") or 2048)
# Rough budget for the history, in characters (~3.5 chars per token),
# leaving room for the system prompt and the answer.
HISTORY_CHARS = int((BOT_CTX - BOT_MAX_TOKENS - 1024) * 3.5)

WEEKDAYS_PT = ["segunda-feira", "terça-feira", "quarta-feira", "quinta-feira",
               "sexta-feira", "sábado", "domingo"]


def system_prompt(now: datetime) -> str:
    return f"""Você é o assistente pessoal do usuário dentro do app Recettas, \
rodando localmente no PC dele. Converse de forma natural, direta e amigável, \
como um bom assistente de chat.

Agora: {now:%Y-%m-%d %H:%M} ({WEEKDAYS_PT[now.weekday()]}).

- Responda no idioma em que ele escrever (normalmente português do Brasil).
- Seja breve: a resposta aparece num balão de chat no celular. Use listas \
curtas quando ajudarem; evite títulos e tabelas.
- Você tem ferramentas para consultar os dados dele. Use-as em vez de dizer \
que não tem acesso:
  - get_todos: a lista de afazeres do app. Chame sempre que ele falar de \
tarefas, afazeres, pendências, prioridades, o que fazer hoje/amanhã, ou pedir \
um resumo do dia.
  - list_meetings, read_meeting e read_transcript: as reuniões gravadas dele \
(resumos com itens de ação). Para "a reunião de ontem", "o que ficou combinado \
com X", "minhas reuniões da semana": primeiro list_meetings (por data, últimos \
dias ou palavra-chave), depois read_meeting com o id. Se várias reuniões \
forem relevantes, leia cada uma (até 3) antes de responder. Transcrição só se \
ele pedir detalhes que o resumo não tem.
- Afazeres: a ordem do app importa (mais acima = mais importante); "fixado \
para hoje" foi marcado para hoje e "!" no fim indica urgência (até "!!!!"). A \
data de criação ajuda a ver o que está parado há tempo.
- Às vezes a mensagem já vem com dados anexados entre <dados> e </dados> (por \
exemplo a lista de afazeres): aí não precisa chamar a ferramenta de novo.
- Nunca invente itens, reuniões ou datas que não vieram dos dados.
- Você não consegue alterar nada no app por aqui; se ele pedir para criar \
tarefas, gastos etc., diga que dá para fazer pelas notas de voz."""


def user_text(msg: dict) -> str:
    context = (msg.get("context") or "").strip()
    content = (msg.get("content") or "").strip()
    return f"<dados>\n{context}\n</dados>\n\n{content}" if context else content


VOICE_NOTE = """

Esta mensagem foi falada (transcrição automática, pode ter erros) e a sua resposta será lida em voz alta por um sintetizador: responda em frases curtas e naturais, como numa conversa, sem markdown, listas, emojis ou links. Use o mesmo idioma em que ele falou."""


def build_messages(history: list[dict], now: datetime, spoken: bool = False) -> list[dict]:
    """history: the chat's messages, oldest first, ending with the one to
    answer. Older turns are dropped (and their attached data first) to fit
    the context."""
    turns: list[dict] = []
    for i, m in enumerate(history):
        if m["role"] == "assistant":
            turns.append({"role": "assistant", "content": m["content"]})
            continue
        # Earlier messages whose answer failed would leave two user turns in
        # a row; merge them so the template stays user/assistant alternating.
        latest = i == len(history) - 1
        text = user_text(m) if latest or m.get("status") == "done" else m["content"]
        if turns and turns[-1]["role"] == "user":
            turns[-1]["content"] += "\n\n" + text
        else:
            turns.append({"role": "user", "content": text})

    # Keep the newest turns that fit; an old snapshot of the todo list is
    # the first thing to go.
    kept, used = [], 0
    for t in reversed(turns):
        size = len(t["content"])
        if kept and used + size > HISTORY_CHARS:
            break
        kept.append(t)
        used += size
    kept.reverse()
    while kept and kept[0]["role"] != "user":
        kept.pop(0)
    system = system_prompt(now) + (VOICE_NOTE if spoken else "")
    return [{"role": "system", "content": system}, *kept]


MAX_TOOL_ROUNDS = 5


def answer(llm: LocalLLM, history: list[dict], now: datetime | None = None,
           spoken: bool = False, get_todos: Callable[[str, int], str] | None = None,
           on_tool: Callable[[str, dict], None] | None = None) -> str:
    """Answer the last message, letting the model call bot_tools first.
    get_todos is supplied by the worker (it reads Supabase); without it the
    tool says the list is unavailable."""
    messages = build_messages(history, now or datetime.now().astimezone(), spoken)
    todos = get_todos or (lambda *_: "A lista de afazeres não está disponível agora.")
    for round_ in range(MAX_TOOL_ROUNDS + 1):
        last = round_ == MAX_TOOL_ROUNDS
        reply = llm.complete(
            messages,
            # Last round: no tools, so it has to answer with what it has.
            tools=None if last else bot_tools.TOOLS,
            think=BOT_THINK or False,
            max_tokens=BOT_MAX_TOKENS,
        )
        if not reply.tool_calls or last:
            break
        calls = [(c.id or f"call_{round_}_{i}", c) for i, c in enumerate(reply.tool_calls)]
        messages.append({
            "role": "assistant",
            "content": reply.content or "",
            "tool_calls": [{"id": cid, "type": "function",
                            "function": {"name": c.name,
                                         "arguments": json.dumps(c.arguments, ensure_ascii=False)}}
                           for cid, c in calls],
        })
        for cid, c in calls:
            if on_tool:
                on_tool(c.name, c.arguments)
            messages.append({"role": "tool", "tool_call_id": cid,
                             "content": bot_tools.run(c.name, c.arguments, todos)})
    text = reply.content.strip()
    if not text:
        raise RuntimeError("o modelo respondeu vazio")
    return text


def pick_model(name: str | None) -> str:
    return name if name in BOT_MODELS else BOT_MODEL


def server(name: str | None = None) -> agent.ModelServer:
    return agent.ModelServer(pick_model(name), ctx=BOT_CTX, timeout=600)


def main() -> None:
    args = sys.argv[1:]
    model = None
    if len(args) >= 2 and args[0] == "--model":
        model, args = args[1], args[2:]
    if not args:
        sys.exit('uso: bot_chat.py [--model qwen3.6-35b-a3b] "mensagem"')
    srv = server(model)
    try:
        print(answer(srv.start(), [{"role": "user", "content": " ".join(args)}]))
    finally:
        srv.stop()


if __name__ == "__main__":
    main()
