"""Print what's in the kitchen, as saved by "Guardar o que há na cozinha".

Used by the /receitas Claude command (~/.claude/commands/receitas.md).
Reads pantry_items (migration 042) straight from Supabase with the
transcriber's service role key (transcriber/.env), so it needs no login
and no packages: stdlib only.

Saves add up (nothing is replaced): prints everything said in the last
N days (--dias, default 30), newest first, each item once (its newest
mention), with when it was said, so the caller judges what is recent
enough to still be in the kitchen.

    python scripts/receitas/fetch_pantry.py [--dias N]

Output (stdout, JSON):
    {"dia": "2026-11-02", "hoje": true, "dias": ["2026-11-02", ...],
     "itens": [{"nome": "Ovo", "quantidade": "meia dúzia",
                "quando": "2026-11-02 14:30", "dias_atras": 0}, ...]}
"""
import argparse
import json
import sys
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ENV = ROOT / "transcriber" / ".env"
DEFAULT_URL = "https://jixjuabvprbyupmaqtma.supabase.co"


def read_env(path: Path) -> dict:
    env = {}
    if not path.exists():
        return env
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        env[key.strip()] = value.strip().strip('"').strip("'")
    return env


def get(url: str, key: str, table: str, params: dict) -> list:
    query = urllib.parse.urlencode(params, safe="*,.()")
    req = urllib.request.Request(
        f"{url}/rest/v1/{table}?{query}",
        headers={"apikey": key, "Authorization": f"Bearer {key}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as res:
            return json.loads(res.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        if e.code == 404:
            sys.exit(f"Tabela {table} não encontrada: rode migrations/042_pantry_items.sql")
        raise


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--dias", type=int, default=30,
                        help="itens contados nos últimos N dias (padrão 30)")
    args = parser.parse_args()

    env = read_env(ENV)
    url = env.get("SUPABASE_URL") or DEFAULT_URL
    key = env.get("SUPABASE_SERVICE_ROLE_KEY")
    if not key:
        sys.exit(f"SUPABASE_SERVICE_ROLE_KEY não encontrada em {ENV}")

    today = date.today()
    since = today - timedelta(days=max(1, args.dias) - 1)
    rows = get(url, key, "pantry_items", {
        "select": "name,quantity,seen_on,created_at",
        "seen_on": f"gte.{since.isoformat()}",
        "order": "created_at.desc",
    })
    if not rows:
        print(json.dumps({"dia": None, "hoje": False, "dias": [], "itens": []},
                         ensure_ascii=False))
        return

    items, seen, days = [], set(), []
    for row in rows:
        try:
            at = datetime.fromisoformat(row["created_at"]).astimezone()
            day, when = at.date(), f"{at:%Y-%m-%d %H:%M}"
        except (TypeError, ValueError):
            day = date.fromisoformat(row["seen_on"])
            when = day.isoformat()
        if day.isoformat() not in days:
            days.append(day.isoformat())
        name = row["name"].strip()
        if name.casefold() in seen:
            continue
        seen.add(name.casefold())
        items.append({"nome": name, "quantidade": row.get("quantity"),
                      "quando": when, "dias_atras": (today - day).days})

    last_day = date.fromisoformat(days[0])
    print(json.dumps({
        "dia": last_day.isoformat(),
        "hoje": last_day == today,
        "dias": days,
        "itens": items,
    }, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    main()
