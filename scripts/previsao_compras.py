"""Previsão da lista de compras a partir dos gastos dos últimos N dias.

1. Lê `purchases` dos últimos 60 dias (padrão) no Supabase.
2. Junta variações do mesmo produto ("Leite 1L" / "leite líquido",
   "calabresa" / "linguiça calabresa") num nome só, e separa o que é
   coisa de estoque da casa (comida, limpeza, higiene, ração) do resto
   (gasolina, serviços, roupa, lanche na rua...). O agrupamento é feito
   por um modelo (padrão: Qwen4 local; --modelo claude usa a API) e
   guardado em scripts/previsao_compras_grupos.json, que pode ser editado
   à mão; nas próximas execuções só nomes novos vão para o modelo. Se o
   modelo não responder, cai numa normalização simples.
3. Para cada produto: dias de compra, unidades ("x4" no nome conta 4),
   intervalo mediano entre compras = quanto dura, e a data prevista em
   que acaba.
4. Cruza com a lista de compras atual (shopping_items não marcados) e
   com a última "cozinha" salva (pantry_items) para dizer se ainda tem,
   se está acabando, se já acabou ou se já está na lista.

O app pede o mesmo relatório pela tela Compras > Previsão: o worker
(transcriber/worker.py) importa este módulo e grava o resultado em
shopping_forecasts (migrations/053_shopping_forecasts.sql).

Chaves de transcriber/.env (SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY e,
para --modelo claude, ANTHROPIC_API_KEY/CLAUDE_MODEL). O modelo local
precisa do servidor no ar (C:\\dev\\locallama\\start-qwen4-35b-a3b.ps1).

    python scripts/previsao_compras.py [--dias 60] [--modelo qwen4-35b-a3b|claude]
                                       [--md saida.md] [--json saida.json]
                                       [--reagrupar] [--todos]
"""
import argparse
import json
import re
import statistics
import sys
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Callable

ROOT = Path(__file__).resolve().parent.parent
ENV = ROOT / "transcriber" / ".env"
GROUPS = Path(__file__).resolve().parent / "previsao_compras_grupos.json"
LOCALLAMA_DIR = Path(r"C:\dev\locallama")
DEFAULT_URL = "https://jixjuabvprbyupmaqtma.supabase.co"
DEFAULT_MODEL = "qwen4-35b-a3b"
DEFAULT_DAYS = 60
# Nomes por chamada: o modelo local roda com 16k de contexto; a cada lote
# ele recebe os produtos já criados, para os nomes saírem iguais.
LOCAL_CHUNK = 60
CLAUDE_CHUNK = 500
# Dias até acabar para contar como "acabando".
SOON_DAYS = 3
PANTRY_DAYS = 14

# Situação de cada produto, na ordem em que o relatório mostra.
STATUS = {
    "acabou": "provavelmente acabou",
    "acabando": "acabando",
    "na_lista": "já está na lista",
    "tem": "ainda deve ter",
    "uma_vez": "comprado 1 vez só",
}

PROMPT = """Você recebe nomes de itens de gastos e de listas de compras de uma casa \
brasileira (digitados à mão ou ditados por voz, com erros de transcrição), cada um \
com a categoria do gasto quando houver. Para cada nome devolva:

- "produto": o nome canônico do produto, curto, em português, primeira letra \
maiúscula, sem preço, sem quantidade "x4", sem nome de pessoa e sem loja. \
Variações do mesmo produto devem receber exatamente o mesmo nome. Exemplos: \
"Leite 1L", "leite 1l" e "leite líquido" -> "Leite líquido"; "calabresa", \
"calabresa linguiça" e "linguiça calabresa" -> "Linguiça calabresa"; "sabao em po", \
"sabão empo" -> "Sabão em pó"; "refri", "refrigerante", "coca cola" -> "Refrigerante"; \
"ovo", "ovos" -> "Ovos"; "água", "água mineral" -> "Água mineral"; \
"absorvente Carol" -> "Absorvente". Não junte produtos diferentes (leite em pó \
não é leite líquido; leite condensado é outro produto).
- "estoque": true se é algo que a casa compra para ter em casa e vai acabando \
(comida, bebida, tempero, limpeza, higiene, ração e coisas de pet); false para \
o resto (combustível, óleo de moto, serviços, contas, faturas, recarga de \
celular, roupa, ferramentas, material de construção, remédios pontuais, \
refeições e lanches comidos fora, presentes, móveis).

Devolva um item para cada nome recebido, com o campo "nome" igual ao recebido.
"""

SCHEMA = {
    "type": "object",
    "properties": {
        "itens": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "nome": {"type": "string"},
                    "produto": {"type": "string"},
                    "estoque": {"type": "boolean"},
                },
                "required": ["nome", "produto", "estoque"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["itens"],
    "additionalProperties": False,
}

# (nomes com categoria, produtos já conhecidos) -> {nome: {produto, estoque}}
Classifier = Callable[[list[tuple[str, str]], list[str]], dict]


def read_env(path: Path = ENV) -> dict:
    env = {}
    if path.exists():
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"').strip("'")
    return env


def sb_get(url: str, key: str, table: str, params: dict) -> list:
    """GET com paginação (o PostgREST corta em 1000 linhas)."""
    out, offset = [], 0
    while True:
        q = urllib.parse.urlencode({**params, "limit": 1000, "offset": offset}, safe="*,.()")
        req = urllib.request.Request(f"{url}/rest/v1/{table}?{q}",
                                     headers={"apikey": key, "Authorization": f"Bearer {key}"})
        try:
            with urllib.request.urlopen(req, timeout=30) as res:
                page = json.loads(res.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return out  # tabela opcional que não existe (ex.: pantry_items)
            raise
        out.extend(page)
        if len(page) < 1000:
            return out
        offset += 1000


def fetch(url: str, key: str, today: date, dias: int = DEFAULT_DAYS,
          user_id: str | None = None) -> dict:
    """Gastos, lista atual, cozinha recente e categorias (service role)."""
    mine = {"user_id": f"eq.{user_id}"} if user_id else {}
    since = today - timedelta(days=dias)
    cats = {c["id"]: c["name"] for c in sb_get(url, key, "purchase_categories",
                                                {"select": "id,name", **mine})}
    return {
        "cats": cats,
        "purchases": sb_get(url, key, "purchases", {
            "select": "purchase_date,item,valor,category_id", **mine,
            "purchase_date": f"gte.{since.isoformat()}", "order": "purchase_date.asc"}),
        "shopping": sb_get(url, key, "shopping_items",
                           {"select": "item", "is_purchased": "eq.false", **mine}),
        "pantry": sb_get(url, key, "pantry_items", {
            "select": "name,seen_on", **mine, "order": "seen_on.desc",
            "seen_on": f"gte.{(today - timedelta(days=PANTRY_DAYS)).isoformat()}"}),
    }


def key_of(name: str) -> str:
    return " ".join(name.lower().split())


def units_of(name: str) -> int:
    m = re.search(r"\bx\s*(\d{1,2})\b", name.lower())
    return int(m.group(1)) if m else 1


def fallback_product(name: str) -> str:
    """Normalização simples, sem modelo: sem acento, sem preço/quantidade."""
    s = unicodedata.normalize("NFKD", name.lower())
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"\bx\s*\d+\b|\d+([.,]\d+)?|\b(carol|alisson|farmacia)\b", " ", s)
    s = " ".join(s.split())
    s = re.sub(r"s$", "", s) if len(s) > 4 else s
    return s.capitalize() or name


def _prompt(chunk: list[tuple[str, str]], known: list[str]) -> str:
    hint = ("\nProdutos que já existem (use exatamente estes nomes quando for o mesmo "
            "produto):\n" + "; ".join(sorted(set(known))) + "\n") if known else ""
    lines = "\n".join(f"- {n}" + (f" (categoria: {c})" if c else "") for n, c in chunk)
    return f"{PROMPT}{hint}\nNomes:\n{lines}"


def _parse(text: str) -> dict:
    text = text.strip()
    if text.startswith("```"):
        text = text.strip("`").removeprefix("json").strip()
    out = {}
    for it in json.loads(text)["itens"]:
        if it.get("nome") and it.get("produto"):
            out[key_of(it["nome"])] = {"produto": it["produto"].strip(),
                                       "estoque": bool(it.get("estoque"))}
    return out


def llm_classifier(llm, chunk_size: int = LOCAL_CHUNK) -> Classifier:
    """Classificador por cima de um LocalLLM (ou do ClaudeLLM do worker):
    qualquer objeto com complete(messages, response_format=, max_tokens=)."""
    fmt = {"type": "json_schema", "json_schema": {"name": "output", "schema": SCHEMA,
                                                  "strict": True}}
    system = ("Responda só com um JSON que siga este schema:\n"
              + json.dumps(SCHEMA, ensure_ascii=False))

    def classify(names: list[tuple[str, str]], known: list[str]) -> dict:
        out: dict = {}
        known = list(known)
        for i in range(0, len(names), chunk_size):
            chunk = names[i:i + chunk_size]
            log(f"agrupando {i + 1}-{i + len(chunk)} de {len(names)} nomes...")
            reply = llm.complete([{"role": "system", "content": system},
                                  {"role": "user", "content": _prompt(chunk, known)}],
                                 response_format=fmt, max_tokens=8000)
            got = _parse(reply.content)
            out.update(got)
            known += [g["produto"] for g in got.values()]
        return out

    return classify


def claude_classifier(env: dict) -> Classifier:
    """Claude pela API, só com a biblioteca padrão."""
    def classify(names: list[tuple[str, str]], known: list[str]) -> dict:
        out: dict = {}
        known = list(known)
        for i in range(0, len(names), CLAUDE_CHUNK):
            chunk = names[i:i + CLAUDE_CHUNK]
            log(f"Claude: agrupando {i + 1}-{i + len(chunk)} de {len(names)} nomes...")
            body = {
                "model": env.get("CLAUDE_MODEL") or "claude-opus-5-5",
                "max_tokens": 32000,
                "messages": [{"role": "user", "content": _prompt(chunk, known)}],
                "output_config": {"effort": "low",
                                  "format": {"type": "json_schema", "schema": SCHEMA}},
            }
            req = urllib.request.Request(
                "https://api.anthropic.com/v1/messages",
                data=json.dumps(body).encode("utf-8"),
                headers={"x-api-key": env.get("ANTHROPIC_API_KEY", ""),
                         "anthropic-version": "2023-06-01",
                         "content-type": "application/json"})
            with urllib.request.urlopen(req, timeout=600) as res:
                reply = json.loads(res.read().decode("utf-8"))
            got = _parse("".join(b.get("text", "") for b in reply["content"]
                                 if b["type"] == "text"))
            out.update(got)
            known += [g["produto"] for g in got.values()]
        return out

    return classify


def log(msg: str) -> None:
    print(f"  {msg}", file=sys.stderr, flush=True)


def names_of(data: dict) -> dict[str, tuple[str, str]]:
    names: dict[str, tuple[str, str]] = {}
    for p in data["purchases"]:
        names.setdefault(key_of(p["item"]),
                         (p["item"].strip(), data["cats"].get(p["category_id"], "")))
    for s in data["shopping"]:
        names.setdefault(key_of(s["item"]), (s["item"].strip(), "lista de compras"))
    for p in data["pantry"]:
        names.setdefault(key_of(p["name"]), (p["name"].strip(), "item na cozinha"))
    return names


def saved_groups() -> dict:
    return json.loads(GROUPS.read_text("utf-8")) if GROUPS.exists() else {}


def missing_names(names: dict[str, tuple[str, str]], groups: dict) -> list[tuple[str, str]]:
    """Nomes que ainda precisam do modelo; os da normalização simples
    ("auto") são tentados de novo."""
    return [(n, c) for k, (n, c) in names.items() if k not in groups or groups[k].get("auto")]


def load_groups(names: dict[str, tuple[str, str]], classify: Classifier | None,
                regroup: bool = False) -> dict:
    """Agrupamento salvo + os nomes novos pelo modelo (ou normalização simples)."""
    groups = {} if regroup else saved_groups()
    missing = missing_names(names, groups)
    if not missing:
        return groups
    if classify:
        try:
            known = [g["produto"] for g in groups.values() if not g.get("auto")]
            groups.update(classify(missing, known))
        except Exception as e:  # noqa: BLE001 - sem modelo: segue com a normalização simples
            log(f"o modelo falhou ({e}); usando normalização simples.")
    for k, (n, _) in names.items():
        if k not in groups:
            groups[k] = {"produto": fallback_product(n), "estoque": True, "auto": True}
    GROUPS.write_text(json.dumps(dict(sorted(groups.items())), ensure_ascii=False, indent=1),
                      encoding="utf-8")
    return groups


def build_report(data: dict, groups: dict, today: date, dias: int = DEFAULT_DAYS) -> dict:
    """O relatório (JSON) que o app mostra e o Markdown resume."""
    on_list = {groups[key_of(s["item"])]["produto"] for s in data["shopping"]}
    pantry: dict[str, date] = {}
    for p in data["pantry"]:
        pantry.setdefault(groups[key_of(p["name"])]["produto"], date.fromisoformat(p["seen_on"]))

    by_product = defaultdict(lambda: {"dias": defaultdict(int), "valor": 0.0, "nomes": set()})
    for p in data["purchases"]:
        g = groups.get(key_of(p["item"]))
        if not g or not g["estoque"]:
            continue
        d = by_product[g["produto"]]
        d["dias"][date.fromisoformat(p["purchase_date"])] += units_of(p["item"])
        d["valor"] += float(p["valor"] or 0)
        d["nomes"].add(p["item"].strip())

    rows = []
    for prod, d in by_product.items():
        days = sorted(d["dias"])
        gaps = [(b - a).days for a, b in zip(days, days[1:])]
        dura = statistics.median(gaps) if gaps else None
        acaba = days[-1] + timedelta(days=round(dura)) if dura else None
        resta = (acaba - today).days if acaba else None
        if prod in on_list:
            status = "na_lista"
        elif resta is None:
            status = "uma_vez"
        elif resta < 0:
            status = "acabou"
        elif resta <= SOON_DAYS:
            status = "acabando"
        else:
            status = "tem"
        rows.append({
            "produto": prod, "status": status, "compras": len(days),
            "unidades": sum(d["dias"].values()), "dura_dias": dura,
            "ultima": days[-1].isoformat(), "acaba_em": acaba.isoformat() if acaba else None,
            "dias_restantes": resta, "gasto": round(d["valor"], 2),
            "cozinha": pantry[prod].isoformat() if prod in pantry else None,
            "variacoes": sorted(d["nomes"], key=str.lower),
            "datas": [x.isoformat() for x in days],
        })
    order = list(STATUS)
    rows.sort(key=lambda r: (order.index(r["status"]),
                             r["dias_restantes"] if r["dias_restantes"] is not None else 999,
                             -r["compras"], r["produto"]))
    bought = {r["produto"] for r in rows}
    extra = sorted({s["item"].strip() for s in data["shopping"]
                    if groups[key_of(s["item"])]["produto"] not in bought}, key=str.lower)
    return {"hoje": today.isoformat(), "dias": dias, "gastos": len(data["purchases"]),
            "gerado_em": datetime.now().astimezone().isoformat(timespec="seconds"),
            "produtos": rows, "lista_sem_historico": extra}


def to_markdown(report: dict, all_rows: bool = False) -> str:
    br = lambda iso: date.fromisoformat(iso).strftime("%d/%m") if iso else "—"
    rows = report["produtos"]
    shown = rows if all_rows else [r for r in rows if r["status"] != "uma_vez"]
    today = date.fromisoformat(report["hoje"])
    out = [f"# Previsão de compras — {today:%d/%m/%Y}", "",
           f"Gastos dos últimos {report['dias']} dias, só itens de estoque da casa. "
           "*Dura* = intervalo mediano entre compras.", "",
           "| Produto | Situação | Compras | Unid. | Dura (dias) | Última | Acaba em | Gasto |",
           "|---|---|--:|--:|--:|--:|--:|--:|"]
    for r in shown:
        dura = f"{r['dura_dias']:g}" if r["dura_dias"] is not None else "—"
        status = STATUS[r["status"]]
        if r["cozinha"] and r["status"] != "na_lista":
            status += f" (tinha na cozinha em {br(r['cozinha'])})"
        gasto = f"R$ {r['gasto']:.2f}".replace(".", ",")
        out.append(f"| {r['produto']} | {status} | {r['compras']} | {r['unidades']} | "
                   f"{dura} | {br(r['ultima'])} | {br(r['acaba_em'])} | {gasto} |")
    if not all_rows:
        once = [r["produto"] for r in rows if r["status"] == "uma_vez"]
        if once:
            out += ["", f"**Comprados só uma vez** (sem estimativa): {', '.join(sorted(once))}."]
    if report["lista_sem_historico"]:
        out += ["", "**Na lista de compras e sem histórico de gasto no período:** "
                + ", ".join(report["lista_sem_historico"]) + "."]
    out += ["", "## Variações agrupadas", ""]
    out += [f"- **{r['produto']}**: {' · '.join(r['variacoes'])}"
            for r in shown if len(r["variacoes"]) > 1]
    return "\n".join(out) + "\n"


def local_classifier(model: str) -> Classifier | None:
    sys.path.insert(0, str(LOCALLAMA_DIR))
    try:
        from locallm import LocalLLM
    except ImportError as e:
        log(f"locallm indisponível ({e}); usando normalização simples.")
        return None
    llm = LocalLLM(model, timeout=600)
    if not llm.is_up():
        log(f"{model} não está no ar (rode {LOCALLAMA_DIR}\\start-{model}.ps1); "
            "nomes novos ficam com a normalização simples.")
        return None
    return llm_classifier(llm)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dias", type=int, default=DEFAULT_DAYS, help="janela de gastos (padrão 60)")
    ap.add_argument("--modelo", default=DEFAULT_MODEL,
                    help=f"modelo local do C:\\dev\\locallama ou 'claude' (padrão {DEFAULT_MODEL})")
    ap.add_argument("--md", help="salvar o relatório em Markdown neste arquivo")
    ap.add_argument("--json", help="salvar o relatório em JSON neste arquivo")
    ap.add_argument("--reagrupar", action="store_true",
                    help="refazer o agrupamento do zero (ignora o JSON salvo)")
    ap.add_argument("--todos", action="store_true",
                    help="mostrar também os produtos comprados uma vez só")
    args = ap.parse_args()

    env = read_env()
    url = env.get("SUPABASE_URL") or DEFAULT_URL
    key = env.get("SUPABASE_SERVICE_ROLE_KEY")
    if not key:
        sys.exit(f"SUPABASE_SERVICE_ROLE_KEY não encontrada em {ENV}")
    today = date.today()
    data = fetch(url, key, today, args.dias)
    log(f"{len(data['purchases'])} gastos, {len(data['shopping'])} itens na lista, "
        f"{len(data['pantry'])} itens da cozinha ({PANTRY_DAYS} dias).")

    names = names_of(data)
    classify = None

    def lazy(names_, known):  # só sobe/checa o modelo se houver nome novo
        nonlocal classify
        if args.modelo == "claude":
            classify = claude_classifier(env)
        else:
            classify = local_classifier(args.modelo)
        return classify(names_, known) if classify else {}

    groups = load_groups(names, lazy, args.reagrupar)
    report = build_report(data, groups, today, args.dias)
    md = to_markdown(report, args.todos)
    if args.md:
        Path(args.md).write_text(md, encoding="utf-8")
        log(f"Markdown salvo em {args.md}")
    if args.json:
        Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=1),
                                   encoding="utf-8")
        log(f"JSON salvo em {args.json}")
    sys.stdout.reconfigure(encoding="utf-8")
    print(md)


if __name__ == "__main__":
    main()
