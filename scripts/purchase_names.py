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


_MEASURE = re.compile(r"(?<![\d/.,])(\d+(?:[.,]\d+)?)\s*(kg|gr?|ml|lt?|litros?)\b")


def measure(text: str) -> tuple[float, str] | None:
    """O primeiro peso/volume de um texto dobrado, em g ou ml:
    "leite 1,5l" -> (1500.0, "ml"), "400g leite" -> (400.0, "g")."""
    m = _MEASURE.search(text)
    if not m:
        return None
    value = float(m.group(1).replace(",", "."))
    unit = m.group(2)
    if unit in ("kg", "l", "lt", "litro", "litros"):
        value *= 1000
    return value, ("g" if unit in ("kg", "g", "gr") else "ml")


@lru_cache(maxsize=1)
def rules() -> list[dict]:
    """Os produtos do JSON. "tamanho" (opcional) é a embalagem padrão
    ("1l", "400g"); "se_peso" / "se_volume" é o produto quando o nome traz a
    outra medida ("leite 400g" é leite em pó)."""
    data = json.loads(NAMES_FILE.read_text(encoding="utf-8"))
    return [{"nome": p["nome"], "padroes": [re.compile(rx) for rx in p["padroes"]],
             "tamanho": measure(p["tamanho"]) if p.get("tamanho") else None,
             "se_peso": p.get("se_peso"), "se_volume": p.get("se_volume")}
            for p in data["produtos"]]


def product(key: str) -> str | None:
    """O nome padronizado de uma chave já dobrada, ou None."""
    for rule in rules():
        if any(p.search(key) for p in rule["padroes"]):
            return rule["nome"]
    return None


def resolve(item: str) -> tuple[str, int, str | None, list[str]] | None:
    """(produto, quantidade, parcela, pessoas), ou None. O peso/volume do
    nome escolhe entre as formas do produto (leite 1l / leite 400g) e conta
    embalagens: "leite 2l" -> ("Leite", 2, ...)."""
    key, qty, installment, people = split(item)
    name = product(key)
    if name is None:
        return None
    by_name = {r["nome"]: r for r in rules()}
    rule = by_name[name]
    size = measure(fold(item))
    if size and rule["tamanho"] and size[1] != rule["tamanho"][1]:
        other = rule["se_peso"] if size[1] == "g" else rule["se_volume"]
        if other in by_name:
            name, rule = other, by_name[other]
    if size and rule["tamanho"] and size[1] == rule["tamanho"][1]:
        ratio = size[0] / rule["tamanho"][0]
        if ratio >= 2 and abs(ratio - round(ratio)) < 1e-6:
            qty *= round(ratio)
    return name, qty, installment, people


def product_of(item: str) -> str | None:
    """Só o produto, sem quantidade/parcela/pessoas: "2 pães Carol" -> "Pão"."""
    found = resolve(item)
    return found[0] if found else None


def normalize(item: str) -> str | None:
    """O nome padronizado de um gasto, ou None se nenhum produto casar."""
    found = resolve(item)
    if found is None:
        return None
    name, qty, installment, people = found
    if qty > 1:
        name += f" x{qty}"
    if installment:
        name += f" {installment}"
    if people:
        name += f" ({', '.join(people)})"
    return name
