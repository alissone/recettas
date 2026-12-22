"""Data the assistant chat reads and changes, beyond todos/habits/meetings
(bot_tools.py has the tool schemas; worker.py wires these in).

Reads (text for the model):
    pantry_text      what's in the kitchen (pantry_items, latest day)
    recipes_text     the user's and the shared recipes, with ingredients
    trends_text      sleep / weight / gym / water / energy over N days
    news_text        today's g1 Maranhão headlines (same feed as web/print.html)

Actions (each returns (text for the model, action or None); an action has
rows to delete or, for edits, a `restore` with the old values):
    log_weight, log_meter, edit_todo (complete / pin / move / archive)

All take the async Supabase client (service role) and the user's id.
"""
from __future__ import annotations

import asyncio
import gzip
import re
import unicodedata
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from datetime import date, datetime, timedelta, timezone
from email.utils import parsedate_to_datetime

import bot_tools

NEWS_FEED = "https://g1.globo.com/rss/g1/ma/maranhao/"
GZIP_MAGIC = bytes([0x1F, 0x8B])
MAX_SLEEP = timedelta(hours=16)


def _now() -> datetime:
    return datetime.now().astimezone()


def _dm(d: date) -> str:
    return f"{d:%d/%m}"


def _local(ts: str) -> datetime:
    return datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone()


def _fmt(v: float, digits: int = 1) -> str:
    s = f"{v:.{digits}f}".rstrip("0").rstrip(".")
    return s.replace(".", ",")


def _brl(v: float) -> str:
    return f"R$ {v:,.2f}".replace(",", "X").replace(".", ",").replace("X", ".")


def _action(tool: str, summary: str, rows: list[dict], args: dict | None = None) -> dict:
    return {"id": uuid.uuid4().hex[:12], "tool": tool, "args": args or {},
            "summary": summary, "status": "done", "rows": rows}


async def undo(sb, action: dict) -> None:
    """Take an action back: delete what it inserted, restore what it edited."""
    for row in action.get("rows") or []:
        q = sb.table(row["table"])
        if row.get("restore") is not None:
            await q.update(row["restore"]).eq("id", row["id"]).execute()
        else:
            await q.delete().eq("id", row["id"]).execute()


# --- Habits ---

HABIT_LOG_DAYS = 40  # logs fetched: covers this month and a past day


async def fetch_habits(sb, user_id: str) -> tuple[list[dict], list[dict]]:
    """The user's active habits (app order) and their recent logs."""
    habits = await (sb.table("habits")
                    .select("id, name, goal_type, goal_target, goal_unit, period")
                    .eq("user_id", user_id).eq("is_archived", False)
                    .order("sort_order").execute())
    since = (_now().date() - timedelta(days=HABIT_LOG_DAYS)).isoformat()
    logs = await (sb.table("habit_logs").select("habit_id, log_date, value")
                  .eq("user_id", user_id).gte("log_date", since).execute())
    return habits.data, logs.data


# --- Pantry and recipes ---


PANTRY_DAYS = 30


async def pantry_text(sb, user_id: str, days: int | None = None) -> str:
    """Everything said to be in the kitchen in the last N days, newest first,
    one line per save with its date and time. Saves add up (nothing is
    replaced); the model judges what is recent enough to still be there."""
    days = max(1, min(int(days or PANTRY_DAYS), 90))
    today = _now().date()
    since = today - timedelta(days=days - 1)
    rows = await (sb.table("pantry_items").select("name, quantity, seen_on, created_at")
                  .eq("user_id", user_id).gte("seen_on", since.isoformat())
                  .order("created_at", desc=True).execute())
    if not rows.data:
        latest = await (sb.table("pantry_items").select("seen_on").eq("user_id", user_id)
                        .order("seen_on", desc=True).limit(1).execute())
        if latest.data:
            last = date.fromisoformat(latest.data[0]["seen_on"])
            return (f"Nada salvo da cozinha nos últimos {days} dias (último em {_dm(last)}, "
                    f"{(today - last).days} dias atrás; peça days maior para ver).")
        return ("A cozinha ainda não foi salva. Ele pode dizer o que tem (save_pantry) ou "
                "usar 'Guardar o que há na cozinha' numa nota de voz.")
    seen: set[str] = set()
    groups: list[tuple[str, list[str]]] = []  # (when, items), one per save
    for r in rows.data:  # newest mention wins for the same name
        key = r["name"].strip().casefold()
        if key in seen:
            continue
        seen.add(key)
        try:
            at = datetime.fromisoformat(r["created_at"]).astimezone()
            day, hm = at.date(), f" {at:%H:%M}"
        except (TypeError, ValueError):
            day, hm = date.fromisoformat(r["seen_on"]), ""
        ago = (today - day).days
        rel = "hoje" if ago == 0 else "ontem" if ago == 1 else f"{ago} dias atrás"
        when = f"{_dm(day)}{hm} ({rel})"
        item = r["name"] + (f" ({r['quantity']})" if r.get("quantity") else "")
        if groups and groups[-1][0] == when:
            groups[-1][1].append(item)
        else:
            groups.append((when, [item]))
    lines = [f"- {when}: " + ", ".join(items) for when, items in groups]
    return (f"Na cozinha, {len(seen)} itens contados nos últimos {days} dias (cada envio soma, "
            "mais recente primeiro). Julgue pela data o que ainda deve ter: perecíveis "
            "(folhas, frutas maduras, carne fresca) de muitos dias atrás provavelmente "
            "acabaram; grãos, temperos e enlatados duram.\n" + "\n".join(lines))


async def recipes_text(sb, user_id: str, query: str = "", limit: int = 25) -> str:
    q = (sb.table("recipes").select("id, name, total_time, user_id")
         .or_(f"user_id.is.null,user_id.eq.{user_id}").order("name"))
    if query:
        q = q.ilike("name", f"%{query}%")
    recipes = (await q.limit(limit).execute()).data
    if not recipes:
        return "Nenhuma receita salva" + (f" com '{query}'." if query else ".")
    ings = await (sb.table("recipe_ingredients").select("recipe_id, foods(name)")
                  .in_("recipe_id", [r["id"] for r in recipes]).execute())
    by_recipe: dict[str, list[str]] = {}
    for i in ings.data:
        by_recipe.setdefault(i["recipe_id"], []).append((i.get("foods") or {}).get("name") or "?")
    lines = [f"Receitas salvas no app ({len(recipes)}):"]
    for r in recipes:
        time = f", {r['total_time']}" if r.get("total_time") else ""
        lines.append(f"- {r['name']}{time}: " + (", ".join(by_recipe.get(r["id"], [])) or "?"))
    return "\n".join(lines)


# --- Trends ---


async def _sleep(sb, user_id: str, since: datetime) -> str:
    window = since
    # Always at least 14 days, so "this week vs the one before" is real data.
    since = min(since, _now() - timedelta(days=14))
    rows = (await sb.table("sleep_events").select("event_type, occurred_at")
            .eq("user_id", user_id).gte("occurred_at", (since - timedelta(hours=16)).isoformat())
            .order("occurred_at").execute()).data
    nights: list[tuple[date, float, datetime, datetime]] = []
    start = None
    for r in rows:
        at = _local(r["occurred_at"])
        if r["event_type"] == "sleep":
            start = at
        elif start and timedelta(0) < at - start <= MAX_SLEEP:
            if at >= since:
                nights.append((at.date(), (at - start).total_seconds() / 3600, start, at))
            start = None
    if not nights:
        return "Sem registros de sono no período."

    def avg(xs):
        return sum(xs) / len(xs) if xs else 0

    def hm(h):
        return f"{int(h)}h{int(round((h % 1) * 60)):02d}"

    # Main sleep vs naps: 3h+ counts as a night (dated by the wake-up day).
    main = [n for n in nights if n[1] >= NIGHT_HOURS]
    naps = [n for n in nights if n[1] < NIGHT_HOURS]
    today = _now().date()
    out = []
    if main:
        _, h, s, w = main[-1]
        out.append(f"Última noite: {s:%d/%m %H:%M}–{w:%H:%M} ({hm(h)}).")
        hours = [n[1] for n in main]
        last7 = [n[1] for n in main if (today - n[0]).days < 7]
        prev7 = [n[1] for n in main if 7 <= (today - n[0]).days < 14]
        out.append(f"Noites: {len(main)}, média {hm(avg(hours))} "
                   f"(mín {hm(min(hours))}, máx {hm(max(hours))}); "
                   f"dorme em média às {_avg_clock([n[2] for n in main])}, "
                   f"acorda às {_avg_clock([n[3] for n in main])}.")
        if last7:
            out.append(f"Últimos 7 dias: média {hm(avg(last7))} por noite"
                       + (f"; 7 dias antes: {hm(avg(prev7))}" if prev7 else "") + ".")
    if naps:
        out.append(f"Cochilos: {len(naps)}, somando {hm(sum(n[1] for n in naps))} "
                   f"(média {hm(avg([n[1] for n in naps]))}).")
    # Every night of the asked period (for charts), dated by the wake-up day.
    asked = [n for n in main if n[3] >= window][-31:]
    if asked:
        out.append("Cada noite do período (dia em que acordou: horas): " + "; ".join(
            f"{d:%d/%m}: {_fmt(h, 2)}h" for d, h, _, _ in asked))
    out.append("Últimos registros: " + "; ".join(
        f"{s:%d/%m %H:%M}–{w:%H:%M} ({hm(h)}{'' if h >= NIGHT_HOURS else ', cochilo'})"
        for _, h, s, w in nights[-6:]))
    return "\n".join(out)


NIGHT_HOURS = 3


def _avg_clock(times: list[datetime]) -> str:
    """Mean clock time, around noon so 23:30 and 00:30 average to 00:00."""
    mins = [((t.hour * 60 + t.minute) - 720) % 1440 for t in times]
    m = (round(sum(mins) / len(mins)) + 720) % 1440
    return f"{m // 60:02d}:{m % 60:02d}"


async def _weight(sb, user_id: str, since: datetime) -> str:
    rows = (await sb.table("weight_entries").select("weight_kg, recorded_at")
            .eq("user_id", user_id).gte("recorded_at", since.isoformat())
            .order("recorded_at").execute()).data
    if not rows:
        last = (await sb.table("weight_entries").select("weight_kg, recorded_at")
                .eq("user_id", user_id).order("recorded_at", desc=True).limit(1).execute()).data
        return "Sem pesagens no período." + (
            f" Última: {_fmt(float(last[0]['weight_kg']))} kg em "
            f"{_dm(_local(last[0]['recorded_at']).date())}." if last else "")
    ws = [(_local(r["recorded_at"]).date(), float(r["weight_kg"])) for r in rows]
    first, last = ws[0], ws[-1]
    diff = last[1] - first[1]
    return (f"Peso: {len(ws)} pesagens. De {_fmt(first[1])} kg ({_dm(first[0])}) para "
            f"{_fmt(last[1])} kg ({_dm(last[0])}): {'+' if diff >= 0 else ''}{_fmt(diff)} kg. "
            f"Mín {_fmt(min(w for _, w in ws))}, máx {_fmt(max(w for _, w in ws))}.\n"
            "Recentes: " + "; ".join(f"{_dm(d)} {_fmt(w)}" for d, w in ws[-8:]))


async def _gym(sb, user_id: str, since: datetime) -> str:
    rows = (await sb.table("gym_entries")
            .select("entry_date, sets, reps, weight, exercises(name, name_pt)")
            .eq("user_id", user_id).gte("entry_date", since.date().isoformat())
            .order("entry_date").execute()).data
    if not rows:
        return "Sem treinos registrados no período."
    days: dict[str, list[str]] = {}
    best: dict[str, list[tuple[str, float]]] = {}
    for r in rows:
        ex = r.get("exercises") or {}
        name = ex.get("name_pt") or ex.get("name") or "?"
        w = float(r["weight"]) if r.get("weight") is not None else None
        days.setdefault(r["entry_date"], []).append(
            f"{name} {r['sets']}x{r['reps']}" + (f" {_fmt(w)}kg" if w else ""))
        if w:
            best.setdefault(name, []).append((r["entry_date"], w))
    out = [f"Academia: {len(days)} dias de treino."]
    prog = []
    for name, ws in best.items():
        if len(ws) > 1 and ws[-1][1] != ws[0][1]:
            prog.append(f"{name} {_fmt(ws[0][1])}→{_fmt(ws[-1][1])}kg")
    if prog:
        out.append("Carga (primeiro→último): " + "; ".join(prog[:10]))
    for d in list(days)[-6:]:
        out.append(f"{_dm(date.fromisoformat(d))}: " + ", ".join(days[d][:8]))
    return "\n".join(out)


async def _meter(sb, user_id: str, since: datetime, kind: str) -> str:
    unit, label = ("kWh", "Energia") if kind == "energy" else ("m³", "Água")
    rows = (await sb.table("utility_readings").select("value, recorded_at")
            .eq("user_id", user_id).eq("kind", kind)
            .gte("recorded_at", (since - timedelta(days=45)).isoformat())
            .order("recorded_at").execute()).data
    if len(rows) < 2:
        return f"{label}: leituras insuficientes para calcular consumo."
    pts = [(_local(r["recorded_at"]), float(r["value"])) for r in rows]
    in_window = [p for p in pts if p[0] >= since] or pts[-2:]
    start = next((p for p in reversed(pts) if p[0] < in_window[0][0]), in_window[0])
    used = in_window[-1][1] - start[1]
    days = max((in_window[-1][0] - start[0]).total_seconds() / 86400, 0.01)
    price = await _price(sb, user_id, kind)
    cost = f", ≈ {_brl(used * price)} ({_brl(used * price / days * 30)}/mês)" if price else ""
    return (f"{label}: {_fmt(used, 2)} {unit} de {_dm(start[0].date())} a "
            f"{_dm(in_window[-1][0].date())} ({_fmt(used / days, 2)} {unit}/dia{cost}). "
            f"Última leitura: {_fmt(pts[-1][1], 2)} em {_dm(pts[-1][0].date())}.")


async def _price(sb, user_id: str, kind: str) -> float | None:
    col = "energy_price_kwh" if kind == "energy" else "water_price_m3"
    res = await sb.table("utility_prices").select(col).eq("user_id", user_id).execute()
    v = res.data[0].get(col) if res.data else None
    return float(v) if v is not None else None


async def trends_text(sb, user_id: str, metric: str, days: int = 30) -> str:
    days = max(1, min(int(days or 30), 365))
    since = (_now() - timedelta(days=days)).replace(hour=0, minute=0, second=0, microsecond=0)
    if metric == "sleep":
        body = await _sleep(sb, user_id, since)
    elif metric == "weight":
        body = await _weight(sb, user_id, since)
    elif metric == "gym":
        body = await _gym(sb, user_id, since)
    elif metric in ("energy", "water"):
        body = await _meter(sb, user_id, since, metric)
    else:
        return f"Métrica desconhecida: {metric}"
    return f"(últimos {days} dias, desde {_dm(since.date())})\n{body}"


# --- News ---


def _fetch_feed() -> bytes:
    req = urllib.request.Request(NEWS_FEED, headers={"User-Agent": "Mozilla/5.0 recettas-worker"})
    with urllib.request.urlopen(req, timeout=20) as res:
        body = res.read()
    # g1 sends it gzipped whether asked or not.
    return gzip.decompress(body) if body[:2] == GZIP_MAGIC else body


async def news_items(limit: int = 8) -> list[dict]:
    root = ET.fromstring(await asyncio.to_thread(_fetch_feed))
    today = _now().date()
    items = []
    for el in root.iter("item"):
        try:
            at = parsedate_to_datetime(el.findtext("pubDate") or "").astimezone()
        except (TypeError, ValueError):
            continue
        desc = re.sub(r"<[^>]+>", " ", el.findtext("description") or "")
        items.append({"title": (el.findtext("title") or "").strip(),
                      "link": (el.findtext("link") or "").strip(), "at": at,
                      "summary": re.sub(r"\s+", " ", desc).strip()[:220]})
    items.sort(key=lambda i: i["at"], reverse=True)
    todays = [i for i in items if i["at"].date() == today]
    return (todays or items)[:limit]


async def news_text(limit: int = 8) -> str:
    try:
        items = await news_items(max(1, min(int(limit or 8), 20)))
    except Exception as e:  # noqa: BLE001
        return f"Notícias indisponíveis agora ({e})."
    if not items:
        return "Nenhuma notícia no feed agora."
    return ("Notícias do g1 Maranhão (mais recentes primeiro). Mostre cada uma com o link em "
            "markdown [título](link):\n" + "\n".join(
                f"- {i['at']:%d/%m %H:%M} | {i['title']} | {i['link']}"
                + (f"\n  {i['summary']}" if i["summary"] else "") for i in items))


# --- Logging: weight, meters ---


async def log_weight(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    try:
        kg = float(str(args.get("weight_kg")).replace(",", "."))
    except (TypeError, ValueError):
        return "Peso inválido. Pergunte o valor.", None
    if not 20 <= kg <= 300:
        return f"{kg} kg não parece um peso válido. Confirme com o usuário.", None
    prev = (await sb.table("weight_entries").select("weight_kg, recorded_at")
            .eq("user_id", user_id).order("recorded_at", desc=True).limit(1).execute()).data
    res = await sb.table("weight_entries").insert(
        {"user_id": user_id, "weight_kg": kg, "recorded_at": _now().isoformat()}).execute()
    summary = f"Peso: {_fmt(kg)} kg"
    if prev:
        d = kg - float(prev[0]["weight_kg"])
        summary += (f" ({'+' if d >= 0 else ''}{_fmt(d)} kg desde "
                    f"{_dm(_local(prev[0]['recorded_at']).date())})")
    return f"Feito: {summary}", _action(
        "log_weight", summary, [{"table": "weight_entries", "id": res.data[0]["id"]}], {"kg": kg})


async def log_meter(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    kind = "water" if str(args.get("kind")).lower() in ("water", "agua", "água") else "energy"
    unit, label = ("kWh", "Luz") if kind == "energy" else ("m³", "Água")
    try:
        value = float(str(args.get("value")).replace(",", "."))
    except (TypeError, ValueError):
        return "Leitura inválida. Pergunte o número do medidor.", None
    prev = (await sb.table("utility_readings").select("value, recorded_at")
            .eq("user_id", user_id).eq("kind", kind)
            .order("recorded_at", desc=True).limit(1).execute()).data
    now = _now()
    extra = ""
    if prev:
        last, at = float(prev[0]["value"]), _local(prev[0]["recorded_at"])
        if value < last:
            return (f"Não salvei: {_fmt(value, 2)} é menor que a última leitura de {label.lower()} "
                    f"({_fmt(last, 2)} em {_dm(at.date())}). O medidor só aumenta: confirme o "
                    "número com o usuário."), None
        used, days = value - last, max((now - at).total_seconds() / 86400, 0.01)
        price = await _price(sb, user_id, kind)
        extra = (f" (+{_fmt(used, 2)} {unit} em {_fmt(days)} dias"
                 + (f", ≈ {_brl(used * price)}" if price else "") + ")")
    res = await sb.table("utility_readings").insert(
        {"user_id": user_id, "kind": kind, "value": value,
         "recorded_at": now.isoformat()}).execute()
    summary = f"{label}: leitura {_fmt(value, 2)} {unit}{extra}"
    return f"Feito: {summary}", _action(
        "log_meter", summary, [{"table": "utility_readings", "id": res.data[0]["id"]}],
        {"kind": kind, "value": value})


# --- Editing todos ---

TODO_EDITS = {"complete_todo", "pin_todo", "move_todo", "archive_todo"}


def _norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s.casefold())
    return re.sub(r"[^\w ]+", " ", "".join(c for c in s if not unicodedata.combining(c))).strip()


def todo_label(row: dict) -> str:
    kind, meta, body = bot_tools._card(row.get("title") or "")
    first = next((ln.strip() for ln in body.split("\n") if ln.strip()), "")
    if kind == "event":
        return meta.get("title") or first or "evento"
    if kind == "move":
        return f"Levar de {meta.get('from') or '?'} para {meta.get('to') or '?'}"
    return first or "(vazio)"


def find_todo(rows: list[dict], text: str) -> tuple[dict | None, list[dict]]:
    """(match, candidates): one clear match, or the candidates to ask about."""
    key = _norm(text)
    if not key:
        return None, []
    labels = [(r, _norm(todo_label(r))) for r in rows]
    exact = [r for r, lab in labels if lab == key]
    if len(exact) == 1:
        return exact[0], exact
    # Whole words only ("pia" must not match "fisioterapia"); small words
    # like "de", "do", "a" don't have to be there.
    words = [w for w in key.split() if len(w) > 2] or key.split()
    hits = [r for r, lab in labels if all(w in lab.split() for w in words)]
    if len(hits) == 1:
        return hits[0], hits
    if not hits:  # then word prefixes ("documento" ~ "documentos")
        hits = [r for r, lab in labels
                if all(any(t.startswith(w[:5]) for t in lab.split()) for w in words)]
        if len(hits) == 1:
            return hits[0], hits
    return None, hits


async def edit_todo(sb, user_id: str, tool: str, args: dict) -> tuple[str, dict | None]:
    mine = f"user_id.eq.{user_id},assignee_ids.cs.{{{user_id}}}"
    open_rows = (await sb.table("todos")
                 .select("id, user_id, title, sort_order, today_on, is_completed, completed_at")
                 .or_(mine).eq("is_archived", False).eq("is_completed", False)
                 .execute()).data
    row, cands = find_todo(open_rows, str(args.get("todo") or ""))
    if row is None:
        if not cands:
            return (f"Não achei afazer aberto parecido com '{args.get('todo')}'. Use get_todos "
                    "para ver os nomes certos."), None
        return ("Mais de um afazer combina; pergunte qual: "
                + "; ".join(todo_label(r) for r in cands[:8])), None
    label = todo_label(row)
    today = _now().date().isoformat()
    if tool == "complete_todo":
        fields = {"is_completed": True,
                  "completed_at": datetime.now(timezone.utc).isoformat()}
        summary = f"Concluído: {label}"
    elif tool == "pin_todo":
        pin = args.get("pinned", True) not in (False, "false", 0)
        fields = {"today_on": today if pin else None}
        summary = f"{'Fixado para hoje' if pin else 'Desafixado'}: {label}"
    elif tool == "move_todo":
        orders = [r.get("sort_order") or 0 for r in open_rows]
        top = str(args.get("position") or "top") != "bottom"
        fields = {"sort_order": (min(orders) - 1) if top else (max(orders) + 1)}
        summary = f"{'Para o topo' if top else 'Para o fim'}: {label}"
    elif tool == "archive_todo":
        if row["user_id"] != user_id:
            return (f"'{label}' é de outra pessoa (compartilhado): só dá para sair dele pelo "
                    "app."), None
        fields = {"is_archived": True}
        summary = f"Apagado: {label}"
    else:
        return f"Edição desconhecida: {tool}", None
    restore = {k: row.get(k) if k in row else False for k in fields}
    await sb.table("todos").update(fields).eq("id", row["id"]).execute()
    return f"Feito: {summary}", _action(
        tool, summary, [{"table": "todos", "id": row["id"], "restore": restore}])
