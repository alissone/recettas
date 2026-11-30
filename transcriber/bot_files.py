"""Documents and slide decks made by the assistant chat (migration 052).

Documents: the model writes a .md in a simple subset of the "document
format" of C:\\dev\\document (DOCUMENT_SPEC below), saved in C:\\dev\\Guides; it is
built to self-contained HTML (`python -m document build`, which also keeps
a backup in Guides\\backup) and printed to PDF with headless Edge/Chrome.

Slides: the model writes a C:\\dev\\Slides JSON, saved as
C:\\dev\\Slides\\decks\\<date>_<slug>\\presentation.json, built to
slides.pdf by `node generate.js` (1280x720, plus contents\\ notes).

Each file gets a bot_files row (where its source lives on the PC), so
"muda o slide 3" later edits that same source and rebuilds it. Outputs go
to the private bot-files bucket and are attached to the reply.

The writing is a separate model call (the chat's model) with the format
spec, so the chat's own context stays small: the chat model only passes a
title and a brief with everything the file should say.

Try without the app or the database:

    .venv\\Scripts\\python.exe bot_files.py doc "Título" "o que o documento deve ter"
    .venv\\Scripts\\python.exe bot_files.py slides "Título" "o que os slides devem ter"
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import subprocess
import sys
import unicodedata
import uuid
from datetime import datetime
from pathlib import Path

DOCUMENT_DIR = Path(os.environ.get("DOCUMENT_DIR") or r"C:\dev\document")
GUIDES_DIR = Path(os.environ.get("GUIDES_DIR") or r"C:\dev\Guides")
SLIDES_DIR = Path(os.environ.get("SLIDES_DIR") or r"C:\dev\Slides")
DECKS_DIR = SLIDES_DIR / "decks"
BUCKET = "bot-files"
BUILD_TIMEOUT = 300
BROWSERS = [
    os.environ.get("PDF_BROWSER") or "",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
]
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class FileError(RuntimeError):
    """Shown to the model, which tells the user."""


# --- Paths and processes ---


def slug(title: str) -> str:
    s = unicodedata.normalize("NFKD", title.casefold())
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"[^a-z0-9]+", "_", s).strip("_")[:60] or "arquivo"
    return f"{datetime.now():%Y_%m_%d}_{s}"


def _free(path: Path) -> Path:
    """path, or path_2, path_3... if taken."""
    if not path.exists():
        return path
    for n in range(2, 100):
        cand = path.with_name(f"{path.stem}_{n}{path.suffix}")
        if not cand.exists():
            return cand
    raise FileError(f"nomes demais iguais a {path.name}")


def _run(cmd: list[str], cwd: Path | None = None, env: dict | None = None) -> str:
    proc = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=BUILD_TIMEOUT,
                          creationflags=NO_WINDOW)
    out = proc.stdout.decode("utf-8", errors="replace")
    if proc.returncode != 0:
        raise FileError(f"{Path(cmd[0]).name} falhou: {out[-800:]}")
    return out


def _browser() -> str:
    for b in BROWSERS:
        if b and Path(b).exists():
            return b
    raise FileError("Edge/Chrome não encontrado para gerar o PDF (PDF_BROWSER no .env)")


def print_pdf(html: Path, pdf: Path) -> Path:
    _run([_browser(), "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
          f"--print-to-pdf={pdf}", html.resolve().as_uri()])
    if not pdf.exists():
        raise FileError("o navegador não gerou o PDF")
    return pdf


def build_document(md: Path) -> dict[str, Path]:
    """md -> html (next to it, and in Guides) -> pdf."""
    env = {**os.environ, "PYTHONPATH": str(DOCUMENT_DIR) + os.pathsep
           + os.environ.get("PYTHONPATH", "")}
    _run([sys.executable, "-m", "document", "build", str(md), "-o", str(md.parent), "-q"],
         cwd=DOCUMENT_DIR, env=env)
    html = md.with_suffix(".html")
    if not html.exists():
        raise FileError(f"o build não gerou {html.name}")
    return {"html": html, "pdf": print_pdf(html, md.with_suffix(".pdf"))}


def build_slides(js: Path) -> dict[str, Path]:
    node = shutil.which("node")
    if not node:
        raise FileError("Node.js não encontrado no PATH")
    pdf = js.with_name("slides.pdf")
    _run([node, "generate.js", str(js), str(pdf)], cwd=SLIDES_DIR)
    if not pdf.exists():
        raise FileError("o gerador de slides não criou o PDF")
    return {"pdf": pdf, "json": js}


# --- Prompts ---


# The simple subset of C:\dev\document\LANGUAGE.md the assistant uses: text,
# lists, tables, quotes and callouts. No phases, schedules, accordions or
# diagrams (built for project plans, not for these), and it stays small
# enough for the local models.
DOCUMENT_SPEC = """Arquivo .md com front matter YAML e depois Markdown.

---
title: Título do documento
eyebrow: LINHA PEQUENA ACIMA DO TÍTULO (opcional)
standfirst: Um parágrafo de introdução logo abaixo do título (opcional).
meta:
  Data: 30/11/2026
  Autor: Alisson
---

## Primeira seção

Texto normal. **negrito**, *itálico*, `código`, [links](https://...), ==destaque==.

### Subtítulo dentro da seção

- listas com - ou 1.
- [ ] tarefa aberta / - [x] tarefa feita

> Citação.

| Coluna | Valor |
|---|---:|
| Linha | 10 |
| Total | 10 |

(`---:` alinha números à direita; uma linha que começa com Total vira linha de total.)

::: callout Título opcional
Caixa de destaque neutra.
:::

Outras caixas: `::: tip` (verde), `::: warning` (amarela), `::: danger` (vermelha).

Etiquetas na linha: [Alta]{.hi}, [Média]{.med}, [Baixa]{.lo}.

Regras: não escreva `# Título` no corpo (o título vem do front matter); cada `##` abre uma seção; não use outros blocos `:::` além das caixas acima."""


DOC_PROMPT = """Você escreve documentos no "document format" especificado abaixo, que \
vira um HTML/PDF bonito. Responda SOMENTE com o arquivo .md completo (front matter YAML \
+ corpo), sem cercas ``` em volta e sem comentários antes ou depois.

- Português do Brasil, salvo se o pedido for em outra língua.
- Front matter com title (e eyebrow/standfirst/meta quando fizer sentido; meta.Data = \
{today}).
- Simples e bem organizado: seções, listas, tabelas, citações e no máximo algumas \
caixas de destaque. Nada de imagens.
- Use só o conteúdo e os dados do pedido; não invente números, nomes ou fatos.

<especificacao>
{spec}
</especificacao>"""

SLIDES_SPEC = """Formato do JSON (gerador de slides 1280x720):

{
  "meta": {"title": "...", "authors": ["..."], "course": "linha pequena acima do título",
           "professor": "opcional", "city": "opcional"},
  "chapters": [{"title": "Introdução"}, {"title": "..."}],
  "slides": [ ... ]
}

O slide de título e o sumário (com os chapters) são gerados sozinhos. Tipos de slide:
- {"type": "content", "chapter": "Introdução", "title": "...", "layout": "single-col",
   "content": {"type": "text", "items": ["frase curta", "..."]}}
- {"type": "content", "chapter": "...", "title": "...", "layout": "two-col",
   "left": {"type": "text", "items": ["Título da coluna", "..."]},
   "right": {"type": "text", "items": ["Título da coluna", "..."]}}
  (em two-col o primeiro item de cada coluna é o título dela)
- {"type": "conclusion", "title": "Conclusão", "points": ["...", "..."]} (o último)

Regras: 3 a 6 itens por slide, cada um com no máximo ~120 caracteres; sem imagens \
(não há arquivos); "chapter" em todo slide de conteúdo, igual a um dos chapters; \
3 a 6 chapters. "authors" tem só o usuário, a não ser que o pedido diga outros."""

SLIDES_PROMPT = """Você monta apresentações de slides. Responda SOMENTE com o JSON \
completo, sem cercas ``` e sem texto antes ou depois. Português do Brasil, salvo pedido \
em outra língua. Use só o conteúdo do pedido; não invente números ou fatos.

""" + SLIDES_SPEC

EDIT_DOC = """Abaixo está um documento existente no mesmo formato. Aplique as mudanças \
pedidas e devolva o arquivo .md COMPLETO atualizado (mantenha o que não foi pedido para \
mudar).

<documento>
{source}
</documento>

Mudanças pedidas: {instructions}"""

EDIT_SLIDES = """Abaixo está o JSON atual da apresentação. Aplique as mudanças pedidas e \
devolva o JSON COMPLETO atualizado (mantenha o que não foi pedido para mudar). Slides \
são numerados a partir do primeiro de conteúdo como slide 3 (1 = título, 2 = sumário).

<json>
{source}
</json>

Mudanças pedidas: {instructions}"""


def _strip_fences(text: str) -> str:
    text = text.strip()
    m = re.match(r"^```[\w-]*\n(.*?)\n```\s*$", text, re.S)
    return m.group(1).strip() if m else text


def _write(llm, system: str, user: str, max_tokens: int = 6000) -> str:
    kw = {"effort": "medium"} if getattr(llm, "name", "") == "claude" else {}
    reply = llm.complete([{"role": "system", "content": system},
                          {"role": "user", "content": user}],
                         think=False, max_tokens=max_tokens, **kw)
    text = _strip_fences(reply.content or "")
    if not text:
        raise FileError("o modelo não escreveu nada")
    return text


def write_document(llm, title: str, brief: str, source: str | None = None,
                   instructions: str = "") -> str:
    system = DOC_PROMPT.format(today=f"{datetime.now():%d/%m/%Y}", spec=DOCUMENT_SPEC)
    user = (EDIT_DOC.format(source=source, instructions=instructions) if source
            else f"Título: {title}\n\nO que o documento deve ter:\n{brief}")
    md = _write(llm, system, user)
    if not md.startswith("---"):
        md = f"---\ntitle: {title}\n---\n\n{md}"
    return md + "\n"


PLACEHOLDER_AUTHORS = {"", "autor", "author", "nome", "seu nome", "usuario", "usuário"}


def check_slides(data, author: str = "") -> dict:
    """Validate and tidy the model's JSON; FileError says what's wrong.
    author replaces a missing or placeholder authors list."""
    if not isinstance(data, dict) or not isinstance(data.get("slides"), list):
        raise FileError("o JSON precisa de 'meta' e de uma lista 'slides'")
    meta = data.setdefault("meta", {})
    if not meta.get("title"):
        raise FileError("falta meta.title")
    authors = [a for a in (meta.get("authors") or []) if isinstance(a, str)
               and a.strip().casefold() not in PLACEHOLDER_AUTHORS]
    meta["authors"] = authors or ([author] if author else [])
    slides = []
    for i, s in enumerate(data["slides"], start=3):
        kind = s.get("type") if isinstance(s, dict) else None
        if kind == "image-only":
            continue  # no image files to show
        if kind == "conclusion":
            if not s.get("points"):
                raise FileError(f"slide {i}: conclusion sem 'points'")
        elif kind == "content":
            if s.get("layout") == "two-col":
                if not (isinstance(s.get("left"), dict) and isinstance(s.get("right"), dict)):
                    raise FileError(f"slide {i}: two-col precisa de 'left' e 'right'")
                for side in ("left", "right"):
                    if s[side].get("type") != "text":
                        s[side] = {"type": "text", "items": s[side].get("items") or ["—"]}
            else:
                s["layout"] = "single-col"
                c = s.get("content")
                if not isinstance(c, dict) or not c.get("items"):
                    raise FileError(f"slide {i}: content precisa de {{'type': 'text', 'items': [...]}}")
                c["type"] = "text"
            if not s.get("title"):
                raise FileError(f"slide {i}: falta 'title'")
        else:
            raise FileError(f"slide {i}: tipo desconhecido {kind!r}")
        slides.append(s)
    if not slides:
        raise FileError("nenhum slide")
    data["slides"] = slides
    # Summary pages from where each chapter starts (title = 1, summary = 2).
    chapters = []
    for c in data.get("chapters") or []:
        name = c.get("title") if isinstance(c, dict) else str(c)
        page = next((n for n, s in enumerate(slides, start=3)
                     if s.get("chapter") == name or s.get("title") == name), None)
        if name and page:
            chapters.append({"title": name, "page": page})
    if not chapters:
        seen = []
        for n, s in enumerate(slides, start=3):
            name = s.get("chapter") or (s.get("title") if s["type"] == "content" else None)
            if name and name not in seen:
                seen.append(name)
                chapters.append({"title": name, "page": n})
    data["chapters"] = chapters[:8]
    return data


def write_slides(llm, title: str, brief: str, source: str | None = None,
                 instructions: str = "", author: str = "") -> dict:
    user = (EDIT_SLIDES.format(source=source, instructions=instructions) if source
            else f"Título: {title}\n\nO que a apresentação deve ter:\n{brief}")
    error = ""
    for _ in range(2):  # one retry with the problem spelled out
        text = _write(llm, SLIDES_PROMPT, user + error)
        try:
            return check_slides(json.loads(text[text.find("{"):text.rfind("}") + 1]), author)
        except (json.JSONDecodeError, FileError) as e:
            error = f"\n\nSua resposta anterior era inválida ({e}). Responda o JSON completo e válido."
    raise FileError(f"o modelo não gerou um JSON de slides válido: {error.strip()}")


# --- Database and storage ---


async def _upload(sb, user_id: str, file_id: str, version: int,
                  outputs: dict[str, Path]) -> tuple[dict, list[dict]]:
    storage, attachments = {}, []
    types = {"pdf": "application/pdf", "html": "text/html; charset=utf-8",
             "json": "application/json"}
    for fmt, path in outputs.items():
        key = f"{user_id}/{file_id}/v{version}/{path.name}"
        await sb.storage.from_(BUCKET).upload(
            key, path.read_bytes(), {"content-type": types[fmt], "upsert": "true"})
        storage[fmt] = key
        attachments.append({"file_id": file_id, "format": fmt, "name": path.name,
                            "path": key, "version": version})
    return storage, attachments


async def _author(sb, user_id: str) -> str:
    try:
        res = await sb.table("profiles").select("display_name").eq("id", user_id).execute()
        return (res.data[0].get("display_name") or "") if res.data else ""
    except Exception:  # noqa: BLE001 - a deck without author is fine
        return ""


async def create(sb, user_id: str, chat_id: str | None, llm, kind: str, title: str,
                 brief: str) -> tuple[str, list[dict]]:
    """New document/deck. Returns (text for the model, attachments)."""
    title = (title or "").strip() or ("Documento" if kind == "document" else "Apresentação")
    name = slug(title)
    if kind == "document":
        md_text = await asyncio.to_thread(write_document, llm, title, brief)
        GUIDES_DIR.mkdir(parents=True, exist_ok=True)
        source = _free(GUIDES_DIR / f"{name}.md")
        source.write_text(md_text, encoding="utf-8")
        outputs = await asyncio.to_thread(build_document, source)
    else:
        data = await asyncio.to_thread(write_slides, llm, title, brief, None, "",
                                       await _author(sb, user_id))
        folder = _free(DECKS_DIR / name)
        folder.mkdir(parents=True)
        source = folder / "presentation.json"
        source.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        outputs = await asyncio.to_thread(build_slides, source)
    file_id = str(uuid.uuid4())
    storage, attachments = await _upload(sb, user_id, file_id, 1, outputs)
    await sb.table("bot_files").insert({
        "id": file_id, "user_id": user_id, "chat_id": chat_id, "kind": kind, "title": title,
        "source_path": str(source), "outputs": {k: str(v) for k, v in outputs.items()},
        "storage": storage,
    }).execute()
    what = "Documento" if kind == "document" else "Apresentação"
    extra = (f", {len(data['slides']) + 2} slides" if kind == "slides" else "")
    return (f"Feito: {what} '{title}' criado (id={file_id[:8]}{extra}), anexado à resposta "
            f"({', '.join(outputs)}). Fonte no PC: {source}"), attachments


async def find(sb, user_id: str, ref: str = "", kind: str | None = None) -> dict | None:
    q = (sb.table("bot_files").select("*").eq("user_id", user_id)
         .order("updated_at", desc=True).limit(30))
    if kind:
        q = q.eq("kind", kind)
    rows = (await q.execute()).data
    ref = (ref or "").strip().casefold()
    if not ref:
        return rows[0] if rows else None
    for r in rows:
        if r["id"].startswith(ref):
            return r
    words = re.findall(r"\w{3,}", ref)
    hits = [r for r in rows if all(w in r["title"].casefold() for w in words)]
    return hits[0] if hits else None


async def edit(sb, user_id: str, llm, ref: str, instructions: str) -> tuple[str, list[dict]]:
    row = await find(sb, user_id, ref)
    if row is None:
        return ("Não achei esse arquivo. Use list_files para ver os que existem."), []
    source = Path(row["source_path"])
    if not source.exists():
        return f"O arquivo fonte sumiu do PC: {source}", []
    old = source.read_text(encoding="utf-8")
    version = int(row.get("version") or 1) + 1
    # Keep the previous version next to it, in case the edit goes wrong.
    source.with_name(f"{source.stem}.v{version - 1}{source.suffix}").write_text(
        old, encoding="utf-8")
    if row["kind"] == "document":
        new = await asyncio.to_thread(write_document, llm, row["title"], "", old, instructions)
        source.write_text(new, encoding="utf-8")
        outputs = await asyncio.to_thread(build_document, source)
    else:
        data = await asyncio.to_thread(write_slides, llm, row["title"], "", old, instructions,
                                       await _author(sb, user_id))
        source.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        outputs = await asyncio.to_thread(build_slides, source)
    storage, attachments = await _upload(sb, user_id, row["id"], version, outputs)
    await sb.table("bot_files").update({
        "outputs": {k: str(v) for k, v in outputs.items()}, "storage": storage,
        "version": version, "updated_at": datetime.now().astimezone().isoformat(),
    }).eq("id", row["id"]).execute()
    return (f"Feito: '{row['title']}' atualizado para a versão {version} e anexado à "
            f"resposta. Versão anterior guardada em {source.stem}.v{version - 1}"
            f"{source.suffix}."), attachments


async def list_text(sb, user_id: str) -> str:
    rows = (await sb.table("bot_files").select("id, kind, title, source_path, version, updated_at")
            .eq("user_id", user_id).order("updated_at", desc=True).limit(12).execute()).data
    if not rows:
        return "Nenhum documento ou apresentação criado ainda."
    kinds = {"document": "documento", "slides": "slides"}
    return "Arquivos criados (mais recentes primeiro):\n" + "\n".join(
        f"- id={r['id'][:8]} | {kinds[r['kind']]} | {r['title']} | v{r['version']} | "
        f"{r['updated_at'][:10]} | {r['source_path']}" for r in rows)


# --- CLI (no database) ---


def main() -> None:
    import anthropic

    from claude_llm import ClaudeLLM
    args = sys.argv[1:]
    if len(args) < 3 or args[0] not in ("doc", "slides"):
        sys.exit('uso: bot_files.py doc|slides "Título" "o que deve ter"')
    llm = ClaudeLLM(anthropic.Anthropic())
    out = Path.cwd() / "bot_files_test"
    out.mkdir(exist_ok=True)
    if args[0] == "doc":
        src = out / f"{slug(args[1])}.md"
        src.write_text(write_document(llm, args[1], args[2]), encoding="utf-8")
        print(build_document(src))
    else:
        src = out / slug(args[1]) / "presentation.json"
        src.parent.mkdir(exist_ok=True)
        src.write_text(json.dumps(write_slides(llm, args[1], args[2], author="Alisson"),
                                  ensure_ascii=False,
                                  indent=2), encoding="utf-8")
        print(build_slides(src))


if __name__ == "__main__":
    import agent  # noqa: F401  (loads .env, puts locallama on sys.path)
    main()
