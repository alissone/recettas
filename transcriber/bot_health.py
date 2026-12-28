"""The app's Farmácia (Eu > Farmácia, migrations 067 + 068) for the assistant chat.
bot_tools.py has the tool schemas; worker.py wires these in.

Reads (text for the model):
    pharmacy_text    stock, doses, symptoms / illnesses / side effects
    leaflet_text     the manufacturer's leaflet (bula) saved on a medicine

Actions (each returns (text for the model, action or None), as bot_data.py):
    log_dose, log_health_event, end_health_event, save_medication

Stock and the "too early" rule work as in lib/models/pharmacy.dart: each
package (box, bottle) has its own stock, the sum of its
medication_stock_moves minus its doses, in pills or ml; form 'gotas' counts
doses in drops (drops_per_ml).

A pharmacy (user_id on its rows) may be shared by the house, see House.
Symptoms and illnesses (health_events) are always only the user's own.

All take the async Supabase client (service role, so RLS doesn't filter
anything here) and the user's id.
"""
from __future__ import annotations

import re
from collections import Counter
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone

import agent
from bot_data import _action, _fmt, _local, _norm, _now

ME = "Eu"
PAGE = 1000              # the server caps one answer
MAX_DOSES = 150          # doses listed one by one, at most
MAX_EVENTS = 80
LEAFLET_CHARS = 9000

MED_COLUMNS = ("id, name, active_ingredient, strength, form, drops_per_ml, default_dose, "
               "min_interval_hours, low_stock, notes, archived_at, created_at, user_id")
UNITS = {"comprimido": ("comprimido", "comprimidos"), "capsula": ("cápsula", "cápsulas"),
         "liquido": ("ml", "ml"), "gotas": ("gota", "gotas"), "outro": ("unidade", "unidades")}
KINDS = {"sintoma": "sintoma", "doenca": "doença", "efeito": "efeito colateral"}
SEVERITY = {1: "leve", 2: "média", 3: "forte"}


# --- Rows ---


@dataclass
class House:
    """Who the user shares the pharmacy with (pharmacy_members, accepted)."""
    user_id: str
    pharmacies: list[str]       # accounts whose pharmacy they can use, own included
    home: str                   # where new medicines go
    my_name: str                # what the others see on this user's doses
    accounts: dict[str, str]    # the others' name -> account


async def _house(sb, user_id: str) -> House:
    rows = (await sb.table("pharmacy_members").select("*").eq("status", "accepted")
            .or_(f"owner_id.eq.{user_id},member_id.eq.{user_id}")
            .order("created_at").execute()).data
    joined = [r["owner_id"] for r in rows if r["member_id"] == user_id]
    me = (await sb.table("profiles").select("display_name, email")
          .eq("id", user_id).execute()).data
    name = ((me[0].get("display_name") or "").strip()
            or (me[0].get("email") or "").split("@")[0]) if me else ""
    accounts = {}
    for r in rows:
        if r["member_id"] == user_id:
            accounts[r["owner_name"]] = r["owner_id"]
        else:
            accounts[r["member_name"]] = r["member_id"]
    return House(user_id, [user_id, *joined], joined[0] if joined else user_id,
                 name or ME, accounts)


async def _all(sb, table: str, owners: list[str], columns: str = "*",
               archived: bool = False) -> list[dict]:
    rows: list[dict] = []
    while True:
        q = sb.table(table).select(columns).in_("user_id", owners)
        if not archived:
            q = q.is_("archived_at", "null")
        page = (await q.order("id").range(len(rows), len(rows) + PAGE - 1).execute()).data
        rows += page
        if len(page) < PAGE:
            return rows


async def _meds(sb, house: House) -> dict[str, dict]:
    """By id, removed ones included (old doses name them)."""
    rows = await _all(sb, "medications", house.pharmacies, MED_COLUMNS, archived=True)
    return {m["id"]: m for m in rows}


async def _doses(sb, house: House) -> list[dict]:
    """With the user's own under the name 'Eu', as the app shows them."""
    rows = await _all(sb, "medication_doses", house.pharmacies)
    for d in rows:
        if d["taken_by"] == house.user_id:
            d["person"] = ME
    return rows


async def _packages(sb, house: House, doses: list[dict]) -> list[dict]:
    """Every package, oldest first, with `n` (its number among the medicine's,
    finished ones counted, as in the app) and `left`."""
    rows = await _all(sb, "medication_packages", house.pharmacies, archived=True)
    moves = await _all(sb, "medication_stock_moves", house.pharmacies,
                       "id, package_id, amount")
    left: Counter = Counter()
    for m in moves:
        left[m["package_id"]] += float(m["amount"])
    for d in doses:
        if d["package_id"]:
            left[d["package_id"]] -= float(d["amount"])
    rows.sort(key=lambda p: _local(p["created_at"]))
    count: Counter = Counter()
    for p in rows:
        count[p["medication_id"]] += 1
        p["n"] = count[p["medication_id"]]
        p["left"] = left[p["id"]]
    return rows


def _in_use(packages: list[dict], med: dict) -> list[dict]:
    return [p for p in packages if p["medication_id"] == med["id"] and not p.get("archived_at")]


def _next_package(packages: list[dict]) -> dict | None:
    """The first to expire that still has something, else the newest."""
    some = [p for p in packages if p["left"] > 0.0001]
    if some:
        return min(some, key=lambda p: p.get("expires_on") or "9999")
    return packages[-1] if packages else None


def _package_label(p: dict) -> str:
    return f"Caixa {p['n']}" + (f" · {p['place']}" if p.get("place") else "")


def _label(m: dict) -> str:
    return m["name"] + (f" {m['strength']}" if m.get("strength") else "")


def _stock_unit(m: dict) -> str:
    return "ml" if m["form"] == "gotas" else UNITS[m["form"]][1]


def _to_stock(m: dict, dose: float) -> float:
    return dose / float(m["drops_per_ml"]) if m["form"] == "gotas" else dose


def _dose(m: dict, amount: float) -> str:
    v = amount * float(m["drops_per_ml"]) if m["form"] == "gotas" else amount
    return f"{_fmt(v, 2)} {UNITS[m['form']][0 if v < 1.995 else 1]}"


def _same_drug(a: dict, b: dict) -> bool:
    mine = _norm(a.get("active_ingredient") or "")
    return a["id"] == b["id"] or bool(mine) and mine == _norm(b.get("active_ingredient") or "")


def _find(meds: dict[str, dict], text: str) -> tuple[dict | None, list[dict]]:
    """(match, candidates) among the medicines still in the app."""
    key = _norm(text)
    if not key:
        return None, []
    active = [m for m in meds.values() if not m.get("archived_at")]
    for of in (_label, lambda m: m["name"]):
        hits = [m for m in active if _norm(of(m)) == key]
        if len(hits) == 1:
            return hits[0], hits
    words = key.split()

    def all_in(m: dict, cut: int) -> bool:
        have = _norm(f"{_label(m)} {m.get('active_ingredient') or ''}").split()
        return all(any(h == w or (len(w) >= cut and h.startswith(w[:cut])) for h in have)
                   for w in words)

    for cut in (99, 5):  # whole words, then the first letters
        hits = [m for m in active if all_in(m, cut)]
        if hits:
            return (hits[0] if len(hits) == 1 else None), hits
    return None, []


def _which(meds: dict[str, dict], hits: list[dict], text: str) -> str:
    """What to tell the model when _find had no single match."""
    if hits:
        return "Mais de um remédio combina; pergunte qual: " + "; ".join(_label(m) for m in hits)
    names = "; ".join(_label(m) for m in meds.values() if not m.get("archived_at"))
    return (f"'{text}' não está na farmácia. Cadastrados: {names or 'nenhum'}. Se for um remédio "
            "novo, ofereça cadastrar (save_medication) e depois registre a dose.")


def _person(value, known: list[str]) -> str:
    name = str(value or "").strip()
    if not name or name.casefold() in ("eu", "me", "mim", "usuário", "usuario", "user"):
        return ME
    return next((p for p in known if p.casefold() == name.casefold()), name)


def _known(house: House, rows: list[dict]) -> list[str]:
    """Names in use, the people who share the pharmacy first."""
    return list(dict.fromkeys([*house.accounts, *(r["person"] for r in rows)]))


# --- Reads ---


def _ago(d: datetime) -> str:
    return f"{d:%d/%m/%Y %H:%M}"


async def pharmacy_text(sb, user_id: str, days: int | None = None, person: str = "") -> str:
    days = max(1, min(int(days or 30), 730))
    now = _now()
    since = now - timedelta(days=days)
    house = await _house(sb, user_id)
    meds = await _meds(sb, house)
    doses = await _doses(sb, house)
    packages = await _packages(sb, house, doses)
    events = await _all(sb, "health_events", [user_id])
    with_leaflet = {r["id"] for r in (
        await sb.table("medications").select("id").in_("user_id", house.pharmacies)
        .not_.is_("leaflet", "null").execute()).data}
    active = sorted((m for m in meds.values() if not m.get("archived_at")),
                    key=lambda m: _norm(m["name"]))
    if not (active or doses or events):
        return ("A farmácia está vazia. Ele pode cadastrar os remédios em Eu > Farmácia ou "
                "pedir aqui (save_medication).")

    out = [f"Remédios em casa ({len(active)}):"]
    for m in active:
        boxes = _in_use(packages, m)
        left = sum(p["left"] for p in boxes)
        bits = [f"restam {_fmt(left, 2)} {_stock_unit(m)}" if boxes else "nenhuma caixa em casa"]
        if m.get("active_ingredient"):
            bits.append(f"princípio ativo: {m['active_ingredient']}")
        if m.get("default_dose"):
            bits.append(f"dose usual: {_dose(m, _to_stock(m, float(m['default_dose'])))}")
        if m.get("min_interval_hours"):
            bits.append(f"intervalo mínimo: {_fmt(float(m['min_interval_hours']))}h")
        if m.get("low_stock") is not None and left <= float(m["low_stock"]):
            bits.append("ACABANDO")
        bits.append("bula salva (read_leaflet)" if m["id"] in with_leaflet else "sem bula salva")
        if m.get("notes"):
            bits.append(f"obs.: {m['notes']}")
        out.append(f"- {_label(m)}: " + "; ".join(bits))
        for p in boxes:
            line = f"  - {_package_label(p)}: {_fmt(p['left'], 2)} {_stock_unit(m)}"
            if p.get("expires_on"):
                exp = date.fromisoformat(p["expires_on"])
                line += f"; {'VENCIDA em' if exp < now.date() else 'vence em'} {exp:%d/%m/%Y}"
            out.append(line)

    boxes_by_id = {p["id"]: p for p in packages}
    who = _person(person, _known(house, doses + events)) if person else None
    title = f"últimos {days} dias" + (f", só {who}" if who else "")
    recent = sorted((d for d in doses if _local(d["taken_at"]) >= since
                     and (who is None or d["person"] == who)),
                    key=lambda d: _local(d["taken_at"]), reverse=True)
    out.append(f"\nDoses ({title}; 'Eu' = o usuário): {len(recent)}")
    counts = Counter((d["person"], d["medication_id"]) for d in recent)
    for (p, mid), n in counts.most_common():
        on = len({_local(d["taken_at"]).date() for d in recent
                  if (d["person"], d["medication_id"]) == (p, mid)})
        out.append(f"- total {p}, {_label(meds[mid])}: {n} dose(s) em {on} dia(s)")
    for d in recent[:MAX_DOSES]:
        m = meds[d["medication_id"]]
        out.append(f"- {_ago(_local(d['taken_at']))} | {d['person']} | {_label(m)} | "
                   f"{_dose(m, float(d['amount']))}"
                   + (f" | {_package_label(boxes_by_id[d['package_id']])}"
                      if d.get("package_id") in boxes_by_id else "")
                   + (f" | para: {d['reason']}" if d.get("reason") else ""))
    if len(recent) > MAX_DOSES:
        out.append(f"(mais {len(recent) - MAX_DOSES} doses antigas não listadas)")

    # Anything still going on counts, whenever it started.
    seen = sorted((e for e in events if (who is None or e["person"] == who)
                   and (not e.get("ended_at") or _local(e["ended_at"]) >= since)),
                  key=lambda e: _local(e["started_at"]), reverse=True)
    out.append(f"\nSintomas, doenças e efeitos colaterais ({title}; só os que o usuário "
               f"anotou, os das outras contas são privados): {len(seen)}")
    for e in seen[:MAX_EVENTS]:
        bits = [e["person"], f"{e['title']} ({KINDS[e['kind']]})"]
        if e.get("severity"):
            bits.append(f"intensidade {SEVERITY[e['severity']]}")
        if e.get("medication_id") in meds:
            bits.append(f"suspeita: {_label(meds[e['medication_id']])}")
        bits.append(f"até {_ago(_local(e['ended_at']))}" if e.get("ended_at")
                    else "sem fim registrado")
        if e.get("notes"):
            bits.append(e["notes"])
        out.append(f"- {_ago(_local(e['started_at']))} | " + " | ".join(bits))
    if len(seen) > MAX_EVENTS:
        out.append(f"(mais {len(seen) - MAX_EVENTS} antigos não listados)")
    return "\n".join(out)


def leaflet_excerpt(text: str, query: str, limit: int = LEAFLET_CHARS) -> str:
    """The paragraphs with the query's words and their neighbours, or the
    start of the leaflet when nothing is asked or found."""
    blocks: list[str] = []
    for line in text.splitlines():
        # Copied from a PDF it can be one endless line: cut it at sentences.
        parts = re.split(r"(?<=[.;:?!])\s+", line.strip()) if len(line) > 600 else [line.strip()]
        blocks += [p for p in parts if p]
    words = [w[:6] for w in _norm(query).split() if len(w) > 3]
    keep: set[int] = set()
    for i, b in enumerate(blocks):
        have = _norm(b).split()
        if any(h.startswith(w) for w in words for h in have):
            keep.update(range(max(0, i - 1), min(len(blocks), i + 4)))
    note = ""
    if not keep:
        if words:
            note = f"(nada com '{query}' na bula; início dela:)\n"
        keep = set(range(len(blocks)))
    out, last = [], -1
    for i in sorted(keep):
        if i != last + 1:
            out.append("...")
        out.append(blocks[i])
        last = i
    body = "\n".join(out)
    if len(body) > limit:
        body = body[:limit] + "\n[... cortado; peça um assunto específico em query]"
    return note + body


async def leaflet_text(sb, user_id: str, medication: str, query: str = "") -> str:
    meds = await _meds(sb, await _house(sb, user_id))
    med, hits = _find(meds, medication)
    if med is None:
        return _which(meds, hits, medication)
    row = (await sb.table("medications").select("leaflet").eq("id", med["id"]).execute()).data
    text = ((row[0].get("leaflet") if row else None) or "").strip()
    if not text:
        return (f"{_label(med)} não tem bula salva (ele pode colar o texto em Eu > Farmácia, "
                "tocando no remédio). Se responder com conhecimento geral, diga que não veio "
                "da bula.")
    return f"Bula de {_label(med)}, texto salvo por ele:\n\n{leaflet_excerpt(text, query)}"


# --- Actions ---


def moment(args: dict, now: datetime, day_key: str = "date",
           time_key: str = "time") -> tuple[datetime | None, str]:
    """(when it happened, what to ask instead)."""
    day = now.date()
    if args.get(day_key):
        found = agent.resolve_day(args[day_key], day, future=False)
        if found is None or found > day:
            return None, f"Dia inválido: {args[day_key]}. Pergunte o dia."
        day = found
    said = str(args.get(time_key) or "").strip()
    if not said:
        if day == now.date():
            return now, ""
        return None, "Não registrei: falta a hora aproximada. Pergunte ao usuário."
    m = re.fullmatch(r"(\d{1,2})(?:\s*[:h]\s*(\d{2})?)?(?::\d{2})?", said.lower())
    if not m or int(m[1]) > 23 or int(m[2] or 0) > 59:
        return None, f"Hora inválida: {said}. Use HH:MM (24h)."
    at = datetime(day.year, day.month, day.day, int(m[1]), int(m[2] or 0)).astimezone()
    if at > now:
        return None, (f"Não registrei: {at:%d/%m %H:%M} ainda não chegou. Foi ontem "
                      "(date='yesterday')? Confirme.")
    return at, ""


def _positive(value) -> float | None:
    try:
        v = float(str(value).replace(",", "."))
    except (TypeError, ValueError):
        return None
    return v if 0 < v < 100000 else None


def _iso(at: datetime) -> str:
    return at.astimezone(timezone.utc).isoformat()


async def log_dose(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    house = await _house(sb, user_id)
    meds = await _meds(sb, house)
    text = str(args.get("medication") or "")
    med, hits = _find(meds, text)
    if med is None:
        return _which(meds, hits, text), None
    at, problem = moment(args, _now())
    if at is None:
        return problem, None
    if args.get("amount") not in (None, ""):
        dose = _positive(args["amount"])
        if dose is None:
            return f"Quantidade inválida: {args['amount']}.", None
    elif med.get("default_dose"):
        dose = float(med["default_dose"])
    elif med["form"] in ("liquido", "gotas"):
        return (f"Não registrei: quanto de {_label(med)} ({UNITS[med['form']][1]})? "
                "Pergunte."), None
    else:
        dose = 1.0
    doses = await _doses(sb, house)
    boxes = _in_use(await _packages(sb, house, doses), med)
    if args.get("place"):
        place = _norm(str(args["place"]))
        there = [p for p in boxes if place in _norm(_package_label(p))]
        if not there:
            return (f"Não registrei: nenhuma caixa de {_label(med)} em '{args['place']}'. Há: "
                    f"{'; '.join(_package_label(p) for p in boxes) or 'nenhuma'}. Pergunte."), None
        boxes = there
    package = _next_package(boxes)
    person = _person(args.get("person"), _known(house, doses))
    before = max((d for d in doses if d["person"] == person and _local(d["taken_at"]) <= at
                  and _same_drug(med, meds[d["medication_id"]])),
                 key=lambda d: _local(d["taken_at"]), default=None)
    amount = round(_to_stock(med, dose), 4)
    # Taken before the package was counted: already not in the count.
    if package and at < _local(package["created_at"]):
        package = None
    res = await sb.table("medication_doses").insert({
        "user_id": med["user_id"], "medication_id": med["id"],
        "package_id": package["id"] if package else None,
        "taken_by": user_id if person == ME else house.accounts.get(person),
        "person": house.my_name if person == ME else person,
        "taken_at": _iso(at), "amount": amount,
        "reason": str(args.get("reason") or "").strip() or None}).execute()
    summary = f"{person}: {_label(med)}, {_dose(med, amount)}, {at:%d/%m %H:%M}"
    if package:
        summary += f", {_package_label(package)}"
        reply = (f"Feito: {summary}. Restam {_fmt(package['left'] - amount, 2)} "
                 f"{_stock_unit(med)} nela.")
    else:
        reply = f"Feito: {summary}. Não descontou de nenhuma caixa."
    if before:
        other = meds[before["medication_id"]]
        hours = max(float(med.get("min_interval_hours") or 0),
                    float(other.get("min_interval_hours") or 0))
        last = _local(before["taken_at"])
        if at < last + timedelta(hours=hours):
            reply += (f" ATENÇÃO, avise: {person} já tinha tomado {_label(other)} em "
                      f"{last:%d/%m %H:%M}, antes do intervalo mínimo de {_fmt(hours)}h.")
    return reply, _action("log_dose", summary,
                          [{"table": "medication_doses", "id": res.data[0]["id"]}])


async def log_health_event(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    title = str(args.get("title") or "").strip()
    if not title:
        return "Faltou dizer o que foi (title).", None
    kind = args.get("kind") if args.get("kind") in KINDS else "sintoma"
    at, problem = moment(args, _now())
    if at is None:
        return problem, None
    med = None
    house = await _house(sb, user_id)
    if args.get("medication"):
        meds = await _meds(sb, house)
        med, hits = _find(meds, str(args["medication"]))
        if med is None:
            return _which(meds, hits, str(args["medication"])), None
    severity = {"leve": 1, "média": 2, "media": 2, "forte": 3}.get(
        str(args.get("severity") or "").casefold())
    person = _person(args.get("person"), _known(
        house, await _doses(sb, house) + await _all(sb, "health_events", [user_id])))
    res = await sb.table("health_events").insert({
        "user_id": user_id, "person": person, "kind": kind,
        "title": title[:1].upper() + title[1:], "severity": severity, "started_at": _iso(at),
        "medication_id": med["id"] if med else None,
        "notes": str(args.get("notes") or "").strip() or None}).execute()
    summary = f"{person}: {title} ({KINDS[kind]}), {at:%d/%m %H:%M}"
    return f"Feito: {summary}", _action(
        "log_health_event", summary, [{"table": "health_events", "id": res.data[0]["id"]}])


async def end_health_event(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    going = [e for e in await _all(sb, "health_events", [user_id]) if not e.get("ended_at")]
    if args.get("person"):
        who = _person(args["person"], [e["person"] for e in going])
        going = [e for e in going if e["person"] == who]
    words = [w for w in _norm(str(args.get("title") or "")).split() if len(w) > 2]
    hits = [e for e in going
            if all(any(h.startswith(w[:5]) for h in _norm(e["title"]).split()) for w in words)]
    if len(hits) != 1:
        names = "; ".join(f"{e['title']} ({e['person']})" for e in (hits or going)[:8])
        return f"Não sei qual terminou. Em aberto: {names or 'nada'}. Pergunte.", None
    at, problem = moment(args, _now())
    if at is None:
        return problem, None
    e = hits[0]
    at = max(at, _local(e["started_at"]))
    await sb.table("health_events").update({"ended_at": _iso(at), "updated_at": _iso(_now())}) \
        .eq("id", e["id"]).execute()
    summary = f"Passou: {e['title']} ({e['person']}), {at:%d/%m %H:%M}"
    return f"Feito: {summary}", _action("end_health_event", summary, [
        {"table": "health_events", "id": e["id"], "restore": {"ended_at": None}}])


async def save_medication(sb, user_id: str, args: dict) -> tuple[str, dict | None]:
    """A new medicine with its first package, or another package of one that
    is already there."""
    name = str(args.get("name") or "").strip()
    if not name:
        return "Faltou o nome do remédio.", None
    stock = None
    if args.get("stock") not in (None, "", 0):
        stock = _positive(args["stock"])
        if stock is None:
            return f"Quantidade inválida: {args['stock']}.", None
    expires = None
    if args.get("expires_on"):
        try:
            expires = date.fromisoformat(str(args["expires_on"])).isoformat()
        except ValueError:
            return (f"Validade inválida: {args['expires_on']}. Use YYYY-MM-DD (só mês e ano: "
                    "último dia do mês)."), None
    strength = str(args.get("strength") or "").strip() or None
    place = str(args.get("place") or "").strip() or None
    house = await _house(sb, user_id)
    meds = await _meds(sb, house)
    # Exact only: "Dorflex" must not become more stock of "Dorflex Max".
    same = [m for m in meds.values() if not m.get("archived_at")
            and _norm(name) in (_norm(m["name"]), _norm(_label(m)))
            and (not strength or not m.get("strength")
                 or _norm(strength).replace(" ", "") == _norm(m["strength"]).replace(" ", ""))]
    if len(same) > 1:
        return _which(meds, same, name), None
    rows: list[dict] = []
    if same:
        med = same[0]
        if stock is None:
            return (f"{_label(med)} já está cadastrado. Para pôr outra caixa, informe quanto "
                    f"tem nela (stock, em {_stock_unit(med)})."), None
    else:
        form = args.get("form") if args.get("form") in UNITS else "comprimido"
        med = (await sb.table("medications").insert({
            "user_id": house.home, "name": name, "form": form, "strength": strength,
            "active_ingredient": str(args.get("active_ingredient") or "").strip() or None,
            }).execute()).data[0]
        rows.append({"table": "medications", "id": med["id"]})
    if stock is not None or place or expires:
        package = (await sb.table("medication_packages").insert({
            "user_id": med["user_id"], "medication_id": med["id"], "place": place,
            "expires_on": expires}).execute()).data[0]
        # Undoing deletes it, and its stock with it.
        rows.append({"table": "medication_packages", "id": package["id"]})
        if stock is not None:
            await sb.table("medication_stock_moves").insert({
                "user_id": med["user_id"], "package_id": package["id"],
                "amount": round(stock, 4)}).execute()
    added = f", caixa com {_fmt(stock, 2)} {_stock_unit(med)}" if stock is not None else ""
    added += f" ({place})" if place else ""
    summary = f"Farmácia: {_label(med)}{added}"
    return f"Feito: {summary}", _action("save_medication", summary, rows)


READS = {
    "get_pharmacy": lambda sb, uid, a: pharmacy_text(sb, uid, a.get("days"),
                                                     str(a.get("person") or "")),
    "read_leaflet": lambda sb, uid, a: leaflet_text(sb, uid, str(a.get("medication") or ""),
                                                    str(a.get("query") or "")),
}
ACTIONS = {"log_dose": log_dose, "log_health_event": log_health_event,
           "end_health_event": end_health_event, "save_medication": save_medication}
