"""Chats with the local assistant (Chat tab -> robot button in the app).

The app stores each chat in public.bot_chats / public.bot_messages
(migrations/047_bot_chats.sql). A user message arrives with status
'requested'; worker.py claims it, this module builds the prompt from the
chat's history and asks the local model (C:\\dev\\locallama, same as
agent.py), and the worker saves the reply as a role='assistant' message.

A message may carry `context`: data the app attached that the user doesn't
see in the bubble, e.g. their todo list in the app's order for "Resumir meus
afazeres". It is sent to the model right before the message text.

The model stays loaded for BOT_IDLE_SECONDS after the last answer, so a
conversation doesn't wait for a model load on every message; worker.py
unloads it before WhisperX needs the GPU.

Dry run, no database:

    .venv\\Scripts\\python.exe bot_chat.py "qual a capital da Austrália?"
"""
from __future__ import annotations

import json
import os
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Callable

import agent
import bot_tools
from locallm import LocalLLM, LocalLLMError, always_thinks, family

# Default model, and the fallback when the chat's own choice won't start.
BOT_MODEL = os.environ.get("BOT_MODEL") or agent.AGENT_MODEL
# What the app can pick (profiles.assistant_model, migration 050; used by
# every LLM task in worker.py). "claude" is the Anthropic API (claude_llm.py),
# the rest are C:\dev\locallama models. Must match lib/models/bot_chat.dart
# and locallm.py MODELS.
CLAUDE = "claude"
BOT_MODELS = ["qwen3.5-9b", "gemma4-12b", "qwen3.6-35b-a3b", "qwen3.8-27b",
              "qwen3.8-flash-next", "qwen4-35b-a3b", "qwen4-35b-a3b-q8",
              "qwen4-35b-a3b-umtp", "qwen4-35b-a3b-q8-umtp",
              "muse-glimmer", "muse-glimmer-unc", "nemochonk-nano", "nemochonk-nano-unc",
              CLAUDE]
# When a model won't start (e.g. Q8 doesn't fit in RAM and llama-server
# crashes), try a lighter build of it first; BOT_MODEL is the last resort.
FALLBACK = {
    "qwen4-35b-a3b-q8": "qwen4-35b-a3b",
    "qwen4-35b-a3b-q8-umtp": "qwen4-35b-a3b-umtp",
    "qwen4-35b-a3b-umtp": "qwen4-35b-a3b",
    # Their files may not be on the PC yet: the Qwen4 Q4 is always there.
    "muse-glimmer": "qwen4-35b-a3b",
    "muse-glimmer-unc": "qwen4-35b-a3b",
    "nemochonk-nano": "qwen4-35b-a3b",
    "nemochonk-nano-unc": "qwen4-35b-a3b",
}
# A model that failed to start is skipped for this long (straight to its
# fallback), so each message doesn't wait for another crash or timeout.
FAILED_SKIP_SECONDS = int(os.environ.get("BOT_FAILED_SKIP_SECONDS") or 1800)
BOT_CTX = int(os.environ.get("BOT_CTX") or 16384)
# Photos in the chat (migration 059) need a model that sees: the picked one
# if it does, else this one. Only the photos of the last PHOTO_TURNS user
# messages are sent (at most MAX_PHOTOS), older ones are only mentioned.
VISION_MODEL = os.environ.get("VISION_MODEL") or "qwen4-35b-a3b"
PHOTO_TURNS = 3
MAX_PHOTOS = 4
# Rough context cost of one photo, in characters of the history budget.
PHOTO_CHARS = 6000
# "", "low", "medium", "high": thinking answers better but takes longer.
BOT_THINK = os.environ.get("BOT_THINK") or ""
# Models that always think get their own level when BOT_THINK is empty: Muse Glimmer
# under-thinks (xhigh), NemoChonk over-thinks (low scored best).
FAMILY_THINK = {
    "muse-glimmer": os.environ.get("BOT_THINK_MUSE") or "xhigh",
    "nemochonk-nano": os.environ.get("BOT_THINK_NEMO") or "low",
}
# Their thinking shares the context with the answer (locallm adds up to 16k tokens of room).
THINK_CTX = int(os.environ.get("BOT_THINK_CTX") or 49152)
# Muse Glimmer cuts corners: a system-prompt line asking it to check its work. "0" turns it off.
MUSE_DOUBLE_CHECK = (os.environ.get("MUSE_DOUBLE_CHECK") or "1") != "0"
DOUBLE_CHECK = """

Antes de responder, revise o seu raciocínio: confira fatos, números, datas e nomes \
com o que as ferramentas trouxeram e com a mensagem do usuário. Se não tiver certeza \
de algo, diga isso em vez de chutar."""
BOT_IDLE_SECONDS = int(os.environ.get("BOT_IDLE_SECONDS") or 300)
QFN_IDLE_SECONDS = int(os.environ.get("QFN_IDLE_SECONDS") or 7200)
BOT_MAX_TOKENS = int(os.environ.get("BOT_MAX_TOKENS") or 2048)
# Rough budget for the history, in characters (~3.5 chars per token),
# leaving room for the system prompt and the answer.
HISTORY_CHARS = int((BOT_CTX - BOT_MAX_TOKENS - 1024) * 3.5)

# Models that see images only when their vision projector (mmproj-*.gguf) has been downloaded
# into this folder of C:\dev\locallama\models (the start script loads it if it's there).
MMPROJ_DIRS = {
    "muse-glimmer": "Muse-Glimmer-1.5-30B",
    "muse-glimmer-unc": "Muse-Glimmer-1.5-30B-Uncensored",
    "nemochonk-nano": "NemoChonk-Nano-95B-A7B",
    "nemochonk-nano-unc": "NemoChonk-Nano-95B-A7B-Uncensored",
}


def has_vision(name: str | None) -> bool:
    """Claude and the Qwen4 servers see images; Muse / NemoChonk when their mmproj is on disk."""
    name = name or ""
    if name == CLAUDE or name.startswith("qwen4"):
        return True
    folder = MMPROJ_DIRS.get(name)
    if not folder:
        return False
    return any((Path(agent.LOCALLAMA_DIR) / "models" / folder).glob("mmproj*.gguf"))


def think_for(name: str | None) -> str | bool:
    """Thinking level for a chat answer from this model."""
    return BOT_THINK or FAMILY_THINK.get(family(name or "")) or False


def photo_paths(history: list[dict]) -> list[str]:
    """Every photo in the chat, oldest first: [Foto N] is photos[N-1]."""
    return [p for m in history if m.get("role") == "user" for p in (m.get("image_paths") or [])]


def recent_photos(history: list[dict]) -> list[str]:
    """The photos worth sending to the model: from the last PHOTO_TURNS user
    messages, newest MAX_PHOTOS."""
    users = [m for m in history if m.get("role") == "user"][-PHOTO_TURNS:]
    return [p for m in users for p in (m.get("image_paths") or [])][-MAX_PHOTOS:]


WEEKDAYS_PT = ["segunda-feira", "terça-feira", "quarta-feira", "quinta-feira",
               "sexta-feira", "sábado", "domingo"]


def system_prompt(now: datetime) -> str:
    return f"""Você é o assistente pessoal do usuário dentro do app Recettas, \
rodando localmente no PC dele. Converse de forma natural, direta e amigável, \
como um bom assistente de chat.

Use a data e a hora da mensagem mais recente para interpretar pedidos relativos.

- Responda no idioma em que ele escrever (normalmente português do Brasil).
- Seja breve: a resposta aparece num balão de chat no celular. Use listas \
curtas quando ajudarem; evite títulos e tabelas.
- Você tem ferramentas para consultar os dados dele. Use-as em vez de dizer \
que não tem acesso:
  - get_todos: a lista de afazeres do app. Chame sempre que ele falar de \
tarefas, afazeres, pendências, prioridades, o que fazer hoje/amanhã, ou pedir \
um resumo do dia.
  - Prioridade dos afazeres: ele define de dois jeitos. (1) A ordem da lista: \
quanto mais acima, mais importante (os fixados para hoje vêm primeiro). \
(2) Pontos de exclamação no fim do texto: "!" é um pouco urgente, "!!" urgente, \
"!!!" muito urgente e "!!!!" o máximo; o get_todos já marca como "urgência N/4". \
Ao sugerir prioridades ou por onde começar, considere os dois: um item com \
muitos "!" pesa mais, mesmo que esteja mais abaixo na lista. Ao criar um afazer \
urgente (add_todos), ponha os "!" no fim do texto, como ele faz.
  - Quando ele perguntar pelas prioridades ou por onde começar: foque nos \
afazeres e nos eventos que não são diários (compromissos com data, contas, \
tarefas). Ele já vê o topo da lista no app, então não basta repetir os \
primeiros itens: leia a lista inteira e pense nela. Destaque o que tem \
urgência ("!"), prazo ou evento hoje/amanhã, o que está esperando há muito \
tempo e o que é rápido de resolver; agrupe o que dá para fazer junto e diga \
uma ordem sugerida com o motivo em poucas palavras. A rotina diária (vem à \
parte, em "Rotina diária") é menos importante: no máximo uma linha no fim \
lembrando dela, nunca no lugar das tarefas.
  - list_meetings, read_meeting e read_transcript: as reuniões gravadas dele \
(resumos com itens de ação). Para "a reunião de ontem", "o que ficou combinado \
com X", "minhas reuniões da semana": primeiro list_meetings (por data, últimos \
dias ou palavra-chave), depois read_meeting com o id. Se várias reuniões \
forem relevantes, leia cada uma (até 3) antes de responder. Transcrição só se \
ele pedir detalhes que o resumo não tem.
- Você também pode registrar coisas no app quando ele pedir: add_todos \
(tarefas sem data), create_event (lembrete/compromisso num dia), \
add_shopping_items (o que ainda precisa comprar), add_expenses (o que ele já \
gastou, com valor), log_sleep (dormiu/acordou), save_pantry (o que tem na \
cozinha) e log_habit (fez um dos hábitos dele: "meditei", "bebi 3 copos", \
"fui na academia"; get_habits mostra a lista e o que falta), log_weight \
(peso) e log_meter (leitura do medidor de luz ou água). E pode mexer nos \
afazeres que já existem: complete_todo, pin_todo (fixar para hoje), \
move_todo (topo/fim), archive_todo (apagar, só se ele pedir), edit_todos (mudar texto, \
descrição, data ou urgência, e várias mudanças de uma vez) e merge_todos (juntar vários num só).
- Pedido com várias coisas (5, 10, 20 numa mensagem): faça TODAS nesta mesma resposta, sem \
pedir para dividir. (1) Separe o pedido em itens. (2) Ache todos os afazeres citados numa \
chamada só: get_todos com search (um termo curto por item) ou com numbers, se ele citou \
números da Análise completa. Não leia a lista inteira à toa. (3) Chame edit_todos uma vez \
com todas as mudanças, merge_todos uma vez com todos os grupos e add_todos/create_event para \
os novos, usando os códigos #xxxxxx. (4) Se algo voltar como "NÃO feito", corrija e tente de \
novo só aquilo. (5) Confira item por item se não faltou nada e só então responda, dizendo o \
que fez e o que ficou em dúvida. Se um item for ambíguo, faça os outros e pergunte só sobre ele. \
Não mostre os códigos #xxxxxx na resposta.
- Farmácia e saúde: get_pharmacy traz os remédios da casa, quem tomou o quê e quando, \
sintomas, doenças e efeitos colaterais; read_leaflet lê a bula salva. Registre com \
log_dose (alguém tomou), log_health_event (dor, doença, efeito colateral), \
end_health_event (passou) e save_medication (remédio novo ou outra caixa dele). Ao analisar, \
compare as datas das doses com as dos sintomas, diga em quantos registros se baseou e \
não trate coincidência como causa. Para dose, interação e efeito colateral, use a bula; \
se não houver, diga que é conhecimento geral. Não dê diagnóstico nem mande parar um \
remédio receitado: sugira falar com médico ou farmacêutico. Com sinais de urgência (dor \
no peito, falta de ar, desmaio, reação alérgica forte, dose alta demais), diga primeiro \
para procurar atendimento agora (SAMU 192).
- Documentos e slides: quando ele pedir um documento, relatório, resumo em PDF ou \
apresentação, junte antes os dados com as outras ferramentas e chame create_document \
ou create_slides com um brief completo. O arquivo já vai anexado: responda só com 1-2 \
frases, sem colar o conteúdo. Para mudar um arquivo, edit_file (list_files mostra os \
que existem).
- Notas: ele guarda informações em notas no app e marca com estrela as importantes. \
Para perguntas sobre algo que ele pode ter anotado, chame search_notes (read_note lê \
uma inteira). Ao usar um trecho, cite logo depois com o link que veio junto, igual: \
[Título › Seção](note:...#s1); o link abre a nota no ponto citado. Às vezes trechos \
já vêm anexados em <notas>: use-os se responderem à pergunta. Para guardar algo: \
save_note (nova) ou append_note (acrescentar a uma que existe).
- Formatação no chat (só quando ajudar a entender): tabelas markdown; gráfico num bloco \
```chart com JSON {{"type": "bar"|"line"|"pie", "title": "...", "labels": ["..."], \
"series": [{{"name": "...", "data": [números]}}]}} (pie: uma série); números de \
destaque num bloco ```stats com [{{"label": "...", "value": "...", "hint": "opcional"}}]. \
Só com dados reais.
- Outras consultas: get_pantry (o que tem na cozinha) e get_recipes; para \
"o que eu cozinho?", olhe a cozinha e sugira pratos e sucos práticos com o \
que tem, comprando o mínimo (ofereça mandar o que faltar para as compras); \
get_trends (sono, peso, academia, água, luz: médias e tendências); get_news \
(notícias do dia, com os links). Só registre o que ele pediu ou afirmou claramente; se faltar algo \
essencial (o valor de um gasto, o dia de um evento), pergunte antes. Datas: \
escreva o dia como ele falou, em inglês ("tomorrow", "friday", "25"). Depois \
diga em uma frase o que foi feito; dá para desfazer pelo app. Nunca diga \
que anotou, registrou ou marcou algo sem ter chamado a ferramenta nesta \
mensagem e recebido "Feito".
- Afazeres: a ordem do app importa (mais acima = mais importante); "fixado \
para hoje" foi marcado para hoje e "!" no fim indica urgência (até "!!!!"). A \
data de criação ajuda a ver o que está parado há tempo.
- Às vezes a mensagem já vem com dados anexados entre <dados> e </dados> (por \
exemplo a lista de afazeres): aí não precisa chamar a ferramenta de novo.
- Fotos: ele pode anexar fotos; cada uma vem marcada como [Foto N]. Olhe com atenção e \
responda sobre o que ele perguntar (identificar algo, ler um texto, um rótulo, uma planta, \
um prato...); sem pergunta, descreva o que vê em poucas linhas e o que dá para fazer com \
aquilo no app. Fotos antigas podem não estar mais visíveis: aí peça para mandar de novo.
- Cupom fiscal / nota / recibo em foto: se ele pedir para salvar, lançar ou registrar \
(ou mandar o cupom pelo botão de cupom, com o texto pedindo para salvar), chame \
save_receipt com o número da foto, em vez de add_expenses. A leitura dos itens é feita \
à parte e o resultado chega numa mensagem nova: responda só que foi enviado, sem listar \
itens nem valores. Se mandar a foto de um cupom sem dizer nada, pergunte se é para salvar.
- Nunca invente itens, reuniões ou datas que não vieram dos dados.
- Do que já existe no app, você só edita e apaga afazeres. Gastos, compras e outros \
registros já salvos ele muda no próprio app."""


def context_op(context: str | None) -> str | None:
    """The op of a button the worker runs itself (context '{"op": ...}',
    e.g. full_review.OP); None for ordinary attached data."""
    if not (context or "").lstrip().startswith('{"op"'):
        return None
    try:
        return json.loads(context).get("op")
    except ValueError:
        return None


def user_text(msg: dict) -> str:
    context = (msg.get("context") or "").strip()
    if context_op(context):
        context = ""  # an instruction to the worker, not data
    content = (msg.get("content") or "").strip()
    text = f"<dados>\n{context}\n</dados>\n\n{content}" if context else content
    # Matching starred-note sections, found by the worker (bot_notes.context_for).
    notes = (msg.get("notes") or "").strip()
    return f"<notas>\n{notes}\n</notas>\n\n{text}" if notes else text


VOICE_NOTE = """

Esta mensagem foi falada (transcrição automática, pode ter erros) e a sua resposta será lida em voz alta por um sintetizador: responda em frases curtas e naturais, como numa conversa, sem markdown, listas, emojis ou links. Use o mesmo idioma em que ele falou."""


def user_content(m: dict, text: str, numbers: dict[str, int]) -> str | list[dict]:
    """The message's text, with its photos in front: the image itself when
    the worker loaded it (m["images"]: path -> data URL), else a mention."""
    paths = m.get("image_paths") or []
    if not paths:
        return text
    images = m.get("images") or {}
    parts: list[dict] = []
    gone = []
    for p in paths:
        if p in images:
            parts.append({"type": "text", "text": f"[Foto {numbers[p]}]"})
            parts.append({"type": "image_url", "image_url": {"url": images[p]}})
        else:
            gone.append(f"Foto {numbers[p]}")
    if gone:
        text = f"({', '.join(gone)} anexada(s) aqui, não visível agora)\n{text}".strip()
    if not parts:
        return text
    if text:
        parts.append({"type": "text", "text": text})
    return parts


def _parts(content: str | list[dict]) -> list[dict]:
    return content if isinstance(content, list) else [{"type": "text", "text": content}]


def _size(content: str | list[dict]) -> int:
    if isinstance(content, str):
        return len(content)
    return sum(len(p.get("text") or "") if p["type"] == "text" else PHOTO_CHARS
               for p in content)


def build_messages(history: list[dict], now: datetime, spoken: bool = False,
                   model: str | None = None, available=None) -> list[dict]:
    """history: the chat's messages, oldest first, ending with the one to
    answer. Older turns are dropped (and their attached data first) to fit
    the context."""
    numbers = {p: i + 1 for i, p in enumerate(photo_paths(history))}
    turns: list[dict] = []
    for i, m in enumerate(history):
        if m["role"] == "assistant":
            turns.append({"role": "assistant", "content": m["content"]})
            continue
        # Earlier messages whose answer failed would leave two user turns in
        # a row; merge them so the template stays user/assistant alternating.
        latest = i == len(history) - 1
        text = user_text(m) if latest or m.get("status") == "done" else m["content"]
        # Persisted turn times keep old prompts identical across minute boundaries.
        stamp = m.get("created_at")
        when = datetime.fromisoformat(stamp.replace("Z", "+00:00")).astimezone() if stamp else now
        if stamp or latest:
            text = f"[{when:%Y-%m-%d %H:%M}, {WEEKDAYS_PT[when.weekday()]}]\n{text}"
        if available and not m.get("context"):
            need = bot_tools.needed_tool(m.get("content") or "", available)
            if need:
                text += f"\n(Nota do app) Consulte {need} antes de responder se precisar de dados atuais."
        content = user_content(m, text, numbers)
        if turns and turns[-1]["role"] == "user":
            prev = turns[-1]["content"]
            if isinstance(prev, str) and isinstance(content, str):
                turns[-1]["content"] = prev + "\n\n" + content
            else:
                turns[-1]["content"] = _parts(prev) + _parts(content)
        else:
            turns.append({"role": "user", "content": content})

    # Keep the newest turns that fit; an old snapshot of the todo list is
    # the first thing to go.
    kept, used = [], 0
    for t in reversed(turns):
        size = _size(t["content"])
        if kept and used + size > HISTORY_CHARS:
            break
        kept.append(t)
        used += size
    kept.reverse()
    while kept and kept[0]["role"] != "user":
        kept.pop(0)
    system = system_prompt(now) + (VOICE_NOTE if spoken else "")
    if MUSE_DOUBLE_CHECK and family(model or "") == "muse-glimmer":
        system += DOUBLE_CHECK
    return [{"role": "system", "content": system}, *kept]


# Rounds of tool calls in one answer. A long request ("faz estas 20 coisas") may take
# many; a model that only repeats itself is stopped by STUCK_ROUNDS well before.
MAX_TOOL_ROUNDS = int(os.environ.get("BOT_MAX_TOOL_ROUNDS") or 30)
STUCK_ROUNDS = 2
# Context each model has in the shared queue (`ctx` in C:\dev\locallama\llmq.py; per slot).
# qwen4* gets 131072, split in two when the queue runs with parallel 2.
QUEUE_CTX = {
    "qwen3.8-flash-next": 32768, "qwen3.8-27b": 32768, "qwen3.6-35b-a3b": 65536,
    "muse-glimmer": 65536, "nemochonk-nano": 65536, "gemma4-12b": 16384, "qwen3.5-9b": 16384,
}
CLAUDE_CTX = 180_000
# An answer's max_tokens where the context has room: 20 edits in one call don't fit in 2048.
LONG_MAX_TOKENS = int(os.environ.get("BOT_LONG_MAX_TOKENS") or 6144)
OLD_RESULT = (
    "(Resultado antigo, retirado para caber no contexto. Se ainda precisar, consulte de novo.)")
CUT_NOTE = (
    "(Nota do app) Sua última chamada saiu cortada no limite de tamanho e nada dela foi feito. "
    "Refaça em lotes menores, no máximo 8 itens por chamada.")
DONE_WITHOUT_TEXT = "Pronto. O que mudei está logo abaixo; dá para desfazer cada item."
STOPPED_HALFWAY = (
    "Parei antes de terminar. O que já foi feito está logo abaixo, e dá para desfazer cada item. "
    "Peça de novo só o que faltou.")
LAST_ROUND_NOTE = (
    "(Nota do app) Acabaram as consultas desta mensagem: não chame mais ferramentas. Responda "
    "agora com o que já tem. Diga claramente o que foi feito (só o que voltou com 'Feito') e o "
    "que ficou faltando.")
OUT_OF_ROUNDS = (
    "Não consegui terminar: usei todas as consultas desta mensagem antes de chegar à resposta. "
    "Tente pedir em partes menores, poucos itens por vez.")
REPEATED_CALL = (
    "Você já fez esta mesma consulta e o resultado está acima. Não repita: siga com o pedido.")
# Tools that only read: repeating one with the same arguments brings nothing new.
READ_PREFIXES = ("get_", "list_", "read_", "search_")
TODO_WRITES = {"add_todos", "create_event", "edit_todos", "merge_todos", "complete_todo",
               "pin_todo", "move_todo", "archive_todo"}
NO_TODO_CHANGES = "Nenhuma alteração nos afazeres foi confirmada."
TODO_STEP = (
    "(Nota do app) Não termine com uma promessa. Para as alterações autorizadas e claras, "
    "chame as ferramentas agora. Use get_todos com numbers da análise e search por nomes "
    "para obter códigos que faltam. Com os códigos, use edit_todos, merge_todos ou add_todos. "
    "Respeite as exceções do pedido. Não repita alterações já feitas. "
    "Se não puder agir, explique o bloqueio ou peça esclarecimento.")


def visible_text(text: str) -> str:
    """The answer without a tool call the server left as raw text."""
    return re.split(r"<tool_call>|<function=", text, maxsplit=1)[0].strip()


def ctx_tokens(llm) -> int:
    """Context this model is being served with."""
    name = getattr(llm, "name", None) or ""
    if name == CLAUDE:
        return CLAUDE_CTX
    if not getattr(llm, "via_queue", False):  # started by server() below
        return THINK_CTX if always_thinks(name) else BOT_CTX
    return 65536 if name.startswith("qwen4") else QUEUE_CTX.get(family(name), BOT_CTX)


def _prompt_chars(messages: list[dict]) -> int:
    return sum(_size(m.get("content") or "")
               + len(json.dumps(m.get("tool_calls") or "", ensure_ascii=False)) for m in messages)


def drop_old_results(messages: list[dict], room: int, seen: dict[str, dict]) -> None:
    """Empty the oldest reads until the messages fit in `room` characters.
    The newest round stays, and so does what the action tools answered
    (what is already done). seen: read -> its message; a dropped read may
    be made again."""
    used = _prompt_chars(messages)
    newest = max((i for i, m in enumerate(messages) if m["role"] == "assistant"), default=0)
    reads = {id(m): key for key, m in seen.items()}
    for m in messages[:newest]:
        if used <= room:
            return
        if m["role"] != "tool" or not m.get("_read") or len(m["content"]) <= len(OLD_RESULT):
            continue
        used -= len(m["content"]) - len(OLD_RESULT)
        m["content"] = OLD_RESULT
        seen.pop(reads.get(id(m), ""), None)


def quick_shopping(message: dict) -> str | None:
    """Only explicit, single-product commands. Leave qualifiers to the model."""
    if message.get("context") or message.get("image_paths"):
        return None
    match = re.fullmatch(
        r"(?:adiciona|adicione|coloca|coloque|inclua) "
        r"(leite|ovos|arroz|feij[a\u00e3]o|caf[e\u00e9]|a[\u00e7c][u\u00fa]car|sal|banana|p[a\u00e3]o|manteiga)"
        r" na lista de compras[.!]?", (message.get("content") or "").strip(), re.I)
    return match[1].capitalize() if match else None


def chat_effort(model, asked, spoken):
    if model == "qwen3.8-flash-next" and not BOT_THINK and not spoken:
        if re.search(r"\b(planeje|planeja|elabore um plano|analise detalhadamente|"
                     r"compare em detalhes|passo a passo|think deeply|detailed plan)\b", asked, re.I):
            return "high"
    return think_for(model)


def answer(llm: LocalLLM, history: list[dict], now: datetime | None = None,
           spoken: bool = False, ctx: bot_tools.ToolContext | None = None,
           on_tool: Callable[[str, dict], None] | None = None,
           on_text: Callable[[str], None] | None = None) -> str:
    """Answer the last message, letting the model call bot_tools first.
    llm: a LocalLLM or a claude_llm.ClaudeLLM. ctx is supplied by the worker
    (todos from Supabase, actions); without it only meetings work."""
    model = getattr(llm, "name", None)
    ctx = ctx or bot_tools.ToolContext()
    tools = ctx.tools()
    available = {t["function"]["name"] for t in tools}
    asked = (history[-1].get("content") or "") if history else ""
    item = quick_shopping(history[-1]) if history else None
    if item and "add_shopping_items" in available and ctx.act:
        args = {"items": [item], "confidence": 1.0}
        if on_tool:
            on_tool("add_shopping_items", args)
        # Keep validation, action tracking, cancellation and undo in the worker.
        return ctx.act("add_shopping_items", args)

    need = None if history and history[-1].get("context") else bot_tools.needed_tool(asked, available)
    bulk = need == "get_todos" and bot_tools.bulk_todo_request(asked)
    todo_changed = False
    retries = 0
    used_tool = nudged = False
    messages = build_messages(history, now or datetime.now().astimezone(), spoken, model, available)
    if bulk and isinstance(messages[-1]["content"], str):
        messages[-1]["content"] += "\n" + TODO_STEP
    effort = chat_effort(model, asked, spoken)
    context = ctx_tokens(llm)
    max_tokens = max(BOT_MAX_TOKENS, LONG_MAX_TOKENS) if context >= 32768 else BOT_MAX_TOKENS
    # Tokens left for the prompt; models that always think get up to 16k more output (locallm).
    room = context - max_tokens - 1024 - (16384 if always_thinks(model or "") else 0)
    tool_chars = len(json.dumps(tools, ensure_ascii=False))
    chars_per_token = 3.5  # corrected below with what the server counted
    seen: dict[str, dict] = {}  # reads made since the last change -> their result message
    stuck = 0  # rounds in a row that only repeated reads
    changed = cut = False
    for round_ in range(MAX_TOOL_ROUNDS + 1):
        last = round_ == MAX_TOOL_ROUNDS or stuck >= STUCK_ROUNDS
        if last:
            messages.append({"role": "user", "content": LAST_ROUND_NOTE})
        drop_old_results(messages, int(room * chars_per_token) - tool_chars, seen)
        sent_chars = _prompt_chars(messages) + tool_chars
        preview = {}
        if (on_text and not bulk and (not need or used_tool or nudged or last)
                and isinstance(llm, LocalLLM) and model == "qwen3.8-flash-next"):
            preview["on_text"] = on_text
        try:
            reply = llm.complete(
                # "_read" is ours; the servers don't know it.
                [{k: v for k, v in m.items() if k != "_read"} for m in messages], **preview,
                # Sent on the last round too: without them the server doesn't parse a
                # call the model makes anyway, and it would reach the chat as raw text.
                tools=tools,
                think=effort,
                max_tokens=max_tokens,
            )
        except LocalLLMError as e:
            if "Incomplete streamed" in str(e) and not cut and not last:
                cut = True
                messages.append({"role": "user", "content": CUT_NOTE})
                continue
            if changed:
                # An error would make the worker take back everything already done.
                print(f"Chat: parou no meio ({e})", flush=True)
                return STOPPED_HALFWAY
            raise
        usage = reply.raw.get("usage") if isinstance(reply.raw, dict) else None
        if isinstance(usage, dict) and (usage.get("prompt_tokens") or 0) > 1000:
            chars_per_token = sent_chars / usage["prompt_tokens"]
        if bulk and not reply.tool_calls:
            answer_text = visible_text(reply.content)
            promise = re.match(r"^(?:vou|vamos|irei)\b", answer_text, re.I) and "?" not in answer_text
            claimed = re.match(r"^(?:pronto|feito|ajustei|atualizei|juntei|adicionei)\b",
                               answer_text, re.I)
            if not todo_changed and not last and retries < 2 and (
                    promise or claimed or not answer_text or "<tool_call>" in reply.content):
                retries += 1
                messages.append({"role": "user", "content":
                                 f"Nenhuma alteração confirmada (tentativa {retries}). " + TODO_STEP})
                continue
            if promise:
                return STOPPED_HALFWAY if todo_changed else NO_TODO_CHANGES
            if not todo_changed:
                return NO_TODO_CHANGES if claimed else (NO_TODO_CHANGES + " " + answer_text).strip()
            break
        if not reply.tool_calls and not used_tool and not nudged and not last:
            # Answered a live-data question from thin air: once, point it at the tool.
            # Skipped when the message already carries the data (quick buttons).
            if need:
                nudged = True
                messages.append({"role": "user", "content":
                                 f"(Nota do app) Você respondeu sem consultar os dados. Chame a ferramenta "
                                 f"{need} agora e responda só com o que ela trouxer; não "
                                 "invente nada."})
                continue
        if not reply.tool_calls or last:
            break
        if on_text:
            on_text("")
        used_tool = True
        calls = [(c.id or f"call_{round_}_{i}", c) for i, c in enumerate(reply.tool_calls)]
        messages.append({
            "role": "assistant",
            "content": reply.content or "",
            "tool_calls": [{"id": cid, "type": "function",
                            "function": {"name": c.name,
                                         "arguments": json.dumps(c.arguments, ensure_ascii=False)}}
                           for cid, c in calls],
            # Claude's own blocks (thinking included) go back unchanged.
            **({"_claude": reply.raw["claude_content"]}
               if isinstance(reply.raw, dict) and reply.raw.get("claude_content") else {}),
        })
        repeated = 0
        for cid, c in calls:
            if on_tool:
                on_tool(c.name, c.arguments)
            key = c.name + json.dumps(c.arguments, sort_keys=True)
            message = {"role": "tool", "tool_call_id": cid}
            if not c.name.startswith(READ_PREFIXES):
                seen.clear()  # something may have changed: reading again is fine
                message["content"] = bot_tools.run(c.name, c.arguments, ctx)
                changed = changed or message["content"].startswith("Feito")
                if c.name in TODO_WRITES and message["content"].startswith("Feito"):
                    todo_changed = True
            elif key in seen:
                repeated += 1
                message["content"] = REPEATED_CALL
            else:
                message["content"] = bot_tools.run(c.name, c.arguments, ctx)
                message["_read"] = True
                seen[key] = message
            messages.append(message)
        stuck = stuck + 1 if repeated == len(calls) else 0
    text = visible_text(reply.content)
    if not text and changed:
        return STOPPED_HALFWAY if reply.tool_calls or reply.content.strip() else DONE_WITHOUT_TEXT
    if not text and (reply.tool_calls or reply.content.strip()):
        return OUT_OF_ROUNDS
    if not text:
        raise RuntimeError("o modelo respondeu vazio")
    return text


# Chats start with this title (app and tray); the worker names them after
# their first answer, as ChatGPT and Claude do. A rename keeps its name.
DEFAULT_TITLE = "Assistente"
TITLE_PROMPT = (
    "Dê um título curto para esta conversa, de 2 a 6 palavras, no idioma do "
    "usuário, como os títulos de conversas do ChatGPT. Responda só com o "
    "título: sem aspas, sem ponto final, sem emoji."
)


def chat_title(llm: LocalLLM, question: str, answer_text: str) -> str:
    """A short name for a chat from its first exchange, by the model that
    answered it (a LocalLLM or a claude_llm.ClaudeLLM). '' if none came."""
    reply = llm.complete(
        [{"role": "system", "content": TITLE_PROMPT},
         {"role": "user", "content":
          f"Usuário: {question[:2000]}\n\nAssistente: {answer_text[:2000]}"}],
        think=False, max_tokens=40)
    return clean_title(reply.content or "")


def clean_title(text: str) -> str:
    """First line of the model's answer, without thinking, "Título:",
    quotes, markdown or a final period; at most 60 characters."""
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.S)
    line = next((ln for ln in text.splitlines() if ln.strip()), "").strip()
    line = re.sub(r"^t[ií]tulo\s*:\s*", "", line, flags=re.I)
    line = line.strip(" \t\"'“”‘’*#`.").strip()
    return line[:60].rstrip()


def pick_model(name: str | None) -> str:
    return name if name in BOT_MODELS else BOT_MODEL


def server(name: str | None = None) -> agent.ModelServer:
    """A local model's server (CLAUDE gets the default local one)."""
    name = pick_model(name)
    name = BOT_MODEL if name == CLAUDE else name
    return agent.ModelServer(name, ctx=THINK_CTX if always_thinks(name) else BOT_CTX, timeout=600)


def main() -> None:
    args = sys.argv[1:]
    model = None
    if len(args) >= 2 and args[0] == "--model":
        model, args = args[1], args[2:]
    if not args:
        sys.exit('uso: bot_chat.py [--model qwen3.6-35b-a3b] "mensagem"')
    history = [{"role": "user", "content": " ".join(args)}]
    if pick_model(model) == CLAUDE:
        import anthropic
        from claude_llm import ClaudeLLM
        print(answer(ClaudeLLM(anthropic.Anthropic()), history))
        return
    srv = server(model)
    try:
        print(answer(srv.start(), history))
    finally:
        srv.stop()


if __name__ == "__main__":
    main()
