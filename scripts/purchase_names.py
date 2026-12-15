"""Nomes padronizados dos gastos: assets/purchase_names.json aplicado com regex.

Mesmo algoritmo de lib/services/purchase_normalizer.dart (mantenha os dois
iguais). Usado por scripts/padronizar_gastos.py e pelos cupons lidos no PC
(transcriber/worker.py).

    from purchase_names import normalize
    normalize("2 pães Carol")       # 'Pão x2 (Carol)'
    normalize("parafuso telhado")   # None: nenhum produto conhecido
"""
from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path

NAMES_FILE = Path(__file__).resolve().parent.parent / "assets" / "purchase_names.json"

_ACCENTS = str.maketrans("áàâãäéèêëíìîïóòôõöúùûüçñ", "aaaaaeeeeiiiiooooouuuucn")
_PEOPLE = {"carol": "Carol", "alisson": "Alisson", "alice": "Alice"}
_WORD_COUNTS = {"dois": 2, "duas": 2, "tres": 3, "quatro": 4, "cinco": 5, "seis": 6, "dez": 10}
_UNITS = r"(kg|g|l|ml|m|mm|cm|m2|litros?|un|und)\b"


def fold(text: str) -> str:
    """Minúsculas, sem acento, só letras/números/espaço e / . , + %."""
    s = text.lower().translate(_ACCENTS)
    s = re.sub(r"[^a-z0-9/.,+% -]", " ", s)
    return " ".join(s.split())


def split(item: str) -> tuple[str, int, str | None, list[str]]:
    """(chave, quantidade, parcela, pessoas) de um nome de gasto."""
    key = fold(item)
    people = [_PEOPLE[w] for w in key.split() if w in _PEOPLE]
    people = list(dict.fromkeys(people))
    # "academia alisson e carol" -> "academia"
    key = " ".join(re.sub(r"\b(?:e\s+)?(?:carol|alisson|alice)\b", " ", key).split())

    installment = None
    m = re.search(r"\b(\d{1,2})/(\d{1,2})\b", key)
    if m and int(m.group(1)) <= int(m.group(2)):
        installment = f"{int(m.group(1))}/{int(m.group(2))}"
        key = (key[:m.start()] + key[m.end():]).strip()

    qty = 1
    m = re.match(rf"^(\d{{1,3}})\+?\s+(?!{_UNITS})", key)
    if m:
        qty, key = int(m.group(1)), key[m.end():]
    else:
        first, _, rest = key.partition(" ")
        if first in _WORD_COUNTS and rest:
            qty, key = _WORD_COUNTS[first], rest
    # A leading weight/volume says nothing about the product: "800g sabão em pó".
    key = re.sub(r"^\d+(?:[.,]\d+)?\s*(?:kg|g|ml|l|litros?)\s+(?:de\s+)?", "", key)
    m = re.search(r"(?:\bx\s*(\d{1,2})\b|\b(\d{1,2})x\b)", key)
    if m:
        qty = int(m.group(1) or m.group(2))
        key = (key[:m.start()] + key[m.end():]).strip()
    # A unit left at the end, as receipts print it: "tomate kg".
    key = re.sub(r"(?: (?:kg|un|und|pct|pc))+$", "", " ".join(key.split()))
    return key, max(qty, 1), installment, people


@lru_cache(maxsize=1)
def rules() -> list[tuple[str, list[re.Pattern]]]:
    data = json.loads(NAMES_FILE.read_text(encoding="utf-8"))
    return [(p["nome"], [re.compile(rx) for rx in p["padroes"]]) for p in data["produtos"]]


def product(key: str) -> str | None:
    """O nome padronizado de uma chave já dobrada, ou None."""
    for name, patterns in rules():
        if any(p.search(key) for p in patterns):
            return name
    return None


def product_of(item: str) -> str | None:
    """Só o produto, sem quantidade/parcela/pessoas: "2 pães Carol" -> "Pão"."""
    return product(split(item)[0])


def normalize(item: str) -> str | None:
    """O nome padronizado de um gasto, ou None se nenhum produto casar."""
    key, qty, installment, people = split(item)
    name = product(key)
    if name is None:
        return None
    if qty > 1:
        name += f" x{qty}"
    if installment:
        name += f" {installment}"
    if people:
        name += f" ({', '.join(people)})"
    return name
