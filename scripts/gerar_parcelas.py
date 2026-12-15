"""Cria as parcelas que faltam dos gastos parcelados ("Sofá sala 1/10").

Para cada gasto cujo nome termina numa parcela n/m (n < m), cria as parcelas
seguintes, uma por mês, com o mesmo valor, local e categoria: "Sofá sala 2/10"
um mês depois, "Sofá sala 3/10" dois meses depois... até m/m. O app faz o mesmo
sozinho ao criar um gasto parcelado (lib/utils/installments.dart: mesma regra,
mantenha os dois iguais).

Não duplica: as parcelas são agrupadas por usuário + nome (sem a parcela,
ignorando maiúsculas e espaços) + total m; a mais alta que existe é a base, e
só se criam as parcelas acima dela que ainda não existem. Rodar de novo não
muda nada.

Chaves de transcriber/.env (SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY).

    python scripts/gerar_parcelas.py             # prévia
    python scripts/gerar_parcelas.py --aplicar
"""
from __future__ import annotations

import argparse
import calendar
import json
import re
import sys
import urllib.request
from collections import defaultdict
from datetime import date

from previsao_compras import DEFAULT_URL, ENV, read_env, sb_get

# "Sofá sala 1/10", "Academia 7/12 (Carol)": the installment at the end,
# optionally followed by the people (the standard names put them last).
INSTALLMENT = re.compile(r"^(.*?)\s*\b(\d{1,2})\s*/\s*(\d{1,2})(\s*\([^)]*\))?\s*$")


def parse(item: str) -> tuple[str, int, int, str] | None:
    """(antes, n, m, depois) de um nome com parcela n/m no fim, n < m... ou
    n == m (última parcela, nada a criar); None se não for parcela."""
    m = INSTALLMENT.match(item or "")
    if not m:
        return None
    n, total = int(m.group(2)), int(m.group(3))
    if not 1 <= n <= total or total < 2:
        return None
    return m.group(1).strip(), n, total, (m.group(4) or "").strip()


def title(before: str, n: int, total: int, after: str) -> str:
    return " ".join(x for x in (before, f"{n}/{total}", after) if x)


def group_key(user_id: str, before: str, total: int, after: str) -> tuple:
    norm = lambda s: " ".join(s.lower().split())  # noqa: E731
    return user_id, norm(before), total, norm(after)


def add_months(day: date, months: int) -> date:
    """Mesmo dia, N meses depois; no fim do mês se ele for mais curto."""
    month0 = day.month - 1 + months
    year, month = day.year + month0 // 12, month0 % 12 + 1
    return date(year, month, min(day.day, calendar.monthrange(year, month)[1]))


def plan(rows: list[dict]) -> list[dict]:
    """As parcelas que faltam, como linhas para inserir em purchases."""
    groups: dict[tuple, list[tuple[int, dict, tuple]]] = defaultdict(list)
    for r in rows:
        p = parse(r["item"])
        if p:
            before, n, total, after = p
            groups[group_key(r["user_id"], before, total, after)].append((n, r, p))
    out = []
    for items in groups.values():
        have = {n for n, _, _ in items}
        top, base, (before, _, total, after) = max(items, key=lambda x: (x[0], x[1]["purchase_date"]))
        start = date.fromisoformat(base["purchase_date"])
        for k in range(top + 1, total + 1):
            if k in have:
                continue
            out.append({"user_id": base["user_id"],
                        "purchase_date": add_months(start, k - top).isoformat(),
                        "item": title(before, k, total, after),
                        "valor": base["valor"], "local": base.get("local"),
                        "category_id": base.get("category_id")})
    return out


def insert(url: str, key: str, rows: list[dict]) -> None:
    req = urllib.request.Request(
        f"{url}/rest/v1/purchases", method="POST",
        data=json.dumps(rows).encode("utf-8"),
        headers={"apikey": key, "Authorization": f"Bearer {key}",
                 "Content-Type": "application/json", "Prefer": "return=minimal"})
    with urllib.request.urlopen(req, timeout=60):
        pass


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--aplicar", action="store_true", help="criar as parcelas no Supabase")
    args = ap.parse_args()

    env = read_env()
    url = env.get("SUPABASE_URL") or DEFAULT_URL
    key = env.get("SUPABASE_SERVICE_ROLE_KEY")
    if not key:
        sys.exit(f"SUPABASE_SERVICE_ROLE_KEY não encontrada em {ENV}")
    rows = sb_get(url, key, "purchases",
                  {"select": "id,user_id,purchase_date,item,valor,local,category_id",
                   "item": "like.*/*"})
    new = plan(rows)
    print(f"{sum(1 for r in rows if parse(r['item']))} gastos parcelados; "
          f"{len(new)} parcelas a criar.\n")
    for r in sorted(new, key=lambda r: (parse(r["item"])[0].lower(), r["purchase_date"])):
        print(f"  {r['purchase_date']}  {r['item']}  R$ {r['valor']}")
    if not args.aplicar:
        print("\nPrévia: nada foi gravado. Rode com --aplicar para criar as parcelas.")
        return
    for i in range(0, len(new), 100):
        insert(url, key, new[i:i + 100])
    print(f"\n{len(new)} parcelas criadas. No app, puxe para atualizar a lista de Compras.")


if __name__ == "__main__":
    main()
