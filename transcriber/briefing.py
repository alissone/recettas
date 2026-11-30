"""The assistant's own messages (migration 051): the morning briefing and
the Sunday review of old todos. worker.py decides when, picks the model
(the one chosen in the app) and posts the text, spoken by Kokoro, in the
user's "Resumo do dia" chat.

Dry run (no database writes; prints the text):

    .venv\\Scripts\\python.exe briefing.py [--review] [--model claude]
"""
from __future__ import annotations

import asyncio
from datetime import date, datetime, timedelta

import bot_data
import bot_tools

WEEKDAYS = ["segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira",
            "sábado", "domingo"]
TODO_COLUMNS = "id, title, is_completed, category_id, sort_order, created_at, completed_at, today_on"
MEETING_CHARS = 3000      # per meeting summary in the briefing
REVIEW_MIN_DAYS = 21      # a todo this old is up for review
REVIEW_ITEMS = 10


async def _todo_rows(sb, user_id: str) -> tuple[list[dict], dict[str, str]]:
    mine = f"user_id.eq.{user_id},assignee_ids.cs.{{{user_id}}}"
    rows = (await sb.table("todos").select(TODO_COLUMNS).or_(mine)
            .eq("is_archived", False).eq("is_completed", False).execute()).data
    cats = (await sb.table("todo_categories").select("id, name")
            .eq("user_id", user_id).execute()).data
    return rows, {c["id"]: c["name"] for c in cats}


def events_text(rows: list[dict], today: date) -> str:
    """Events today and tomorrow, and the overdue ones, by time."""
    found = []
    for r in rows:
        kind, meta, _ = bot_tools._card(r.get("title") or "")
        if kind != "event" or not meta.get("date"):
            continue
        try:
            day = date.fromisoformat(meta["date"])
        except ValueError:
            continue
        if day <= today + timedelta(days=1):
            found.append((day, meta.get("start") or "", meta.get("title") or "evento"))
    if not found:
        return "Nenhum evento hoje ou amanhã."
    found.sort()
    out = []
    for day, start, title in found:
        when = ("HOJE" if day == today else "amanhã" if day > today
                else f"ATRASADO desde {day:%d/%m}")
        out.append(f"- {title}: {when}" + (f" às {start}" if start else ""))
    return "\n".join(out)


def meetings_text(today: date) -> str:
    """The meetings of the last day that had any (yesterday, or Friday on
    a Monday), up to 3, summaries trimmed."""
    try:
        items = bot_tools.meetings()
    except Exception as e:  # noqa: BLE001
        return f"(reuniões indisponíveis: {e})"
    for back in range(1, 4):
        day = today - timedelta(days=back)
        todays = [m for m in items if m.at.date() == day]
        if todays:
            parts = [f"Reuniões de {WEEKDAYS[day.weekday()]} {day:%d/%m}:"]
            for m in todays[:3]:
                parts.append(f"## {m.at:%H:%M}\n{m.summary()[:MEETING_CHARS]}")
            return "\n\n".join(parts)
    return "Nenhuma reunião nos últimos dias."


async def briefing_data(sb, user_id: str, now: datetime | None = None) -> str:
    now = now or datetime.now().astimezone()
    today = now.date()
    rows, cats = await _todo_rows(sb, user_id)
    habits, logs = await bot_data.fetch_habits(sb, user_id)
    sleep = await bot_data.trends_text(sb, user_id, "sleep", 2)
    news = await bot_data.news_text(6)
    sections = [
        f"Agora: {now:%Y-%m-%d %H:%M} ({WEEKDAYS[now.weekday()]}).",
        "<eventos>\n" + events_text(rows, today) + "\n</eventos>",
        "<afazeres>\n" + bot_tools.todos_text(rows, cats, now, limit=12) + "\n</afazeres>",
        "<habitos>\n" + bot_tools.habits_text(habits, logs, today) + "\n</habitos>",
        "<sono>\n" + sleep + "\n</sono>",
        "<reunioes>\n" + meetings_text(today) + "\n</reunioes>",
        "<noticias>\n" + news + "\n</noticias>",
    ]
    return "\n\n".join(sections)


BRIEFING_PROMPT = """Você é o assistente pessoal do usuário no app Recettas e está mandando, \
por conta própria, o resumo da manhã. Ele vai ler no chat e também ouvir (um sintetizador \
lê o texto). Escreva em português do Brasil, num tom leve e direto, com no máximo ~220 \
palavras, nesta ordem e só com o que existir nos dados:

1. Bom dia e o dia/data numa frase; como foi a noite de sono (só a última noite).
2. Agenda: eventos de hoje com horário, e atrasados se houver.
3. As 3 a 5 prioridades do dia (fixados para hoje primeiro, depois o topo da lista).
4. Hábitos diários que faltam hoje, numa linha.
5. Das reuniões: só os itens de ação/pendências que parecem ser dele, em até 3 tópicos.
6. 3 notícias em uma linha cada, com link em markdown [título](link).

Use tópicos curtos com "-", sem títulos nem tabelas. Nunca invente nada que não esteja \
nos dados. Termine com uma frase curta de incentivo ou oferecendo ajuda."""


REVIEW_PROMPT = f"""Você é o assistente pessoal do usuário no app Recettas e está \
mandando, por conta própria, a revisão semanal dos afazeres parados (domingo). Abaixo \
estão os afazeres abertos mais antigos. Escreva em português do Brasil, direto:

- Uma frase de abertura dizendo quantos itens estão parados há mais de \
{REVIEW_MIN_DAYS} dias.
- Uma lista numerada com cada item (texto curto, há quanto tempo está lá) e UMA \
sugestão: apagar (se parece não fazer mais sentido), fixar para esta semana (se parece \
importante), virar evento com um dia (se tem data natural), ou dividir em algo menor.
- Feche dizendo que ele pode responder aqui mesmo, por exemplo "apaga o 2 e o 5, fixa o \
1", que você faz.

Nunca invente itens; use só a lista."""


def _complete(llm, system: str, data: str) -> str:
    reply = llm.complete([{"role": "system", "content": system},
                          {"role": "user", "content": data}],
                         think=False, max_tokens=1500)
    text = (reply.content or "").strip()
    if not text:
        raise RuntimeError("o modelo respondeu vazio")
    return text


async def briefing_text(sb, user_id: str, llm) -> str:
    data = await briefing_data(sb, user_id)
    return await asyncio.to_thread(_complete, llm, BRIEFING_PROMPT, data)


async def review_text(sb, user_id: str, llm) -> str | None:
    """None when nothing is old enough to review."""
    now = datetime.now().astimezone()
    rows, cats = await _todo_rows(sb, user_id)
    cutoff = (now - timedelta(days=REVIEW_MIN_DAYS)).isoformat()
    stale = [r for r in rows
             if (r.get("created_at") or "9") < cutoff
             and not bot_tools._card(r.get("title") or "")[1].get("repeat")]
    if not stale:
        return None
    text = bot_tools.todos_text(stale, cats, now, limit=REVIEW_ITEMS, order="oldest")
    data = (f"Agora: {now:%Y-%m-%d} ({WEEKDAYS[now.weekday()]}).\n"
            f"{len(stale)} dos {len(rows)} afazeres abertos estão parados há mais de "
            f"{REVIEW_MIN_DAYS} dias; os mais antigos:\n\n{text}")
    return await asyncio.to_thread(_complete, llm, REVIEW_PROMPT, data)


async def _main() -> None:
    import argparse

    import anthropic
    from supabase import acreate_client

    import bot_chat
    import worker
    from claude_llm import ClaudeLLM

    ap = argparse.ArgumentParser()
    ap.add_argument("--review", action="store_true")
    ap.add_argument("--model", default=None)
    a = ap.parse_args()
    sb = await acreate_client(worker.SUPABASE_URL, worker.SUPABASE_KEY)
    uid = (await sb.table("bot_chats").select("user_id").limit(1).execute()).data[0]["user_id"]
    srv = None
    if bot_chat.pick_model(a.model) == bot_chat.CLAUDE:
        llm = ClaudeLLM(anthropic.Anthropic())
    else:
        srv = bot_chat.server(a.model)
        llm = await asyncio.to_thread(srv.start)
    try:
        if a.review:
            print(await review_text(sb, uid, llm) or "(nada parado para revisar)")
        else:
            print(await briefing_text(sb, uid, llm))
    finally:
        if srv:
            await asyncio.to_thread(srv.stop)


if __name__ == "__main__":
    asyncio.run(_main())
