"""Padroniza os nomes dos gastos antigos com assets/purchase_names.json.

O app faz isso por mês (Compras > ⋮ > Padronizar nomes); este script passa
em todos os gastos dos últimos N dias de uma vez. Sem --aplicar só mostra o
que mudaria: os produtos, quantos nomes viraram cada um e os nomes que
nenhum produto reconhece (para crescer a lista).

Chaves de transcriber/.env (SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY).

    python scripts/padronizar_gastos.py                 # prévia, último ano
    python scripts/padronizar_gastos.py --dias 730
    python scripts/padronizar_gastos.py --aplicar
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from datetime import date, timedelta

from previsao_compras import DEFAULT_URL, ENV, read_env, sb_get
from purchase_names import normalize, product_of


def patch(url: str, key: str, ids: list[str], item: str) -> None:
    """Troca o nome de vários gastos numa requisição."""
    q = urllib.parse.urlencode({"id": f"in.({','.join(ids)})"}, safe="(),.")
    req = urllib.request.Request(
        f"{url}/rest/v1/purchases?{q}", method="PATCH",
        data=json.dumps({"item": item}).encode("utf-8"),
        headers={"apikey": key, "Authorization": f"Bearer {key}",
                 "Content-Type": "application/json", "Prefer": "return=minimal"})
    with urllib.request.urlopen(req, timeout=30):
        pass


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dias", type=int, default=365, help="janela de gastos (padrão 365)")
    ap.add_argument("--aplicar", action="store_true", help="gravar os nomes novos no Supabase")
    ap.add_argument("--sem-produto", type=int, default=40,
                    help="quantos nomes sem produto listar (padrão 40)")
    args = ap.parse_args()

    env = read_env()
    url = env.get("SUPABASE_URL") or DEFAULT_URL
    key = env.get("SUPABASE_SERVICE_ROLE_KEY")
    if not key:
        sys.exit(f"SUPABASE_SERVICE_ROLE_KEY não encontrada em {ENV}")
    since = (date.today() - timedelta(days=args.dias)).isoformat()
    rows = sb_get(url, key, "purchases", {"select": "id,item", "purchase_date": f"gte.{since}"})

    changes: dict[str, list[str]] = defaultdict(list)   # nome novo -> ids
    sources: dict[str, Counter] = defaultdict(Counter)  # produto -> nomes antigos
    unmatched: Counter = Counter()
    for r in rows:
        new = normalize(r["item"])
        if new is None:
            unmatched[r["item"].strip()] += 1
            continue
        sources[product_of(r["item"])][r["item"]] += 1
        if new != r["item"]:
            changes[new].append(r["id"])

    distinct = len({r["item"] for r in rows})
    n_changed = sum(len(v) for v in changes.values())
    print(f"{len(rows)} gastos desde {since}, {distinct} nomes diferentes.")
    print(f"{len(sources)} produtos padrão reconhecidos; {n_changed} gastos mudariam de nome; "
          f"{sum(unmatched.values())} gastos ({len(unmatched)} nomes) sem produto.\n")
    for product in sorted(sources):
        olds = sources[product]
        print(f"{product}  <- {len(olds)} nomes, {sum(olds.values())} gastos")
    if unmatched and args.sem_produto:
        print(f"\nSem produto (os {min(args.sem_produto, len(unmatched))} mais comuns):")
        for item, n in unmatched.most_common(args.sem_produto):
            print(f"  {n:3}  {item}")

    if not args.aplicar:
        print("\nPrévia: nada foi gravado. Rode com --aplicar para trocar os nomes.")
        return
    for new, ids in changes.items():
        for i in range(0, len(ids), 100):
            patch(url, key, ids[i:i + 100], new)
    print(f"\n{n_changed} gastos renomeados. No app, puxe para atualizar a lista de Compras.")


if __name__ == "__main__":
    main()
