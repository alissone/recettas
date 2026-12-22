"""Claude behind the same interface as C:\\dev\\locallama's LocalLLM.

bot_chat.answer, agent.plan and the worker's tasks build OpenAI-style
messages and tools and call llm.complete(...). ClaudeLLM takes exactly that,
converts it for the Anthropic Messages API and returns a locallm Reply, so
"claude" is just one more choice in the assistant's model picker.

Tool loops: the reply's raw Anthropic content (thinking blocks included)
is in reply.raw["claude_content"]; the caller stores it on the assistant
message under "_claude" and it is sent back unchanged on the next round,
as the API requires.

If Claude can't be reached (no internet, API down, bad key) and a fallback
is given, the call is answered by the local default model instead;
`used` says which one answered.
"""
from __future__ import annotations

import json
import os
import sys
from typing import Any, Callable

import anthropic

sys.path.insert(0, os.environ.get("LOCALLAMA_DIR") or r"C:\dev\locallama")
from locallm import LocalLLMError, Reply, ToolCall  # noqa: E402

CLAUDE_MODEL = os.environ.get("CLAUDE_MODEL") or "claude-opus-5-5"
# Models that accept the server-side refusal fallback.
FALLBACK_MODELS = {"claude-opus-5-5", "claude-opus-5", "claude-fable-5-1",
                   "claude-fable-5-2", "claude-sonnet-5-5"}
MAX_TOKENS = 16000


def _tools(tools: list[dict] | None) -> list[dict]:
    out = []
    for t in tools or []:
        fn = t.get("function", t)
        out.append({"name": fn["name"], "description": fn.get("description", ""),
                    "input_schema": fn.get("parameters") or {"type": "object", "properties": {}}})
    return out


def _messages(messages: list[dict]) -> tuple[str, list[dict]]:
    """OpenAI-style chat -> (system, Anthropic messages). Consecutive
    tool results go back in one user message; same-role turns are merged."""
    system: list[str] = []
    out: list[dict] = []

    def add(role: str, blocks: list[dict]) -> None:
        if out and out[-1]["role"] == role:
            out[-1]["content"].extend(blocks)
        else:
            out.append({"role": role, "content": list(blocks)})

    for m in messages:
        role = m.get("role")
        if role == "system":
            system.append(m.get("content") or "")
        elif role == "tool":
            add("user", [{"type": "tool_result", "tool_use_id": m["tool_call_id"],
                          "content": m.get("content") or ""}])
        elif role == "assistant":
            if m.get("_claude"):
                add("assistant", m["_claude"])
                continue
            blocks: list[dict] = []
            if (m.get("content") or "").strip():
                blocks.append({"type": "text", "text": m["content"]})
            for tc in m.get("tool_calls") or []:
                fn = tc["function"]
                args = fn.get("arguments") or "{}"
                blocks.append({"type": "tool_use", "id": tc["id"], "name": fn["name"],
                               "input": json.loads(args) if isinstance(args, str) else args})
            if blocks:
                add("assistant", blocks)
        else:
            content = m.get("content") or ""
            if isinstance(content, list):  # text + photos (bot_chat.user_content)
                blocks = [b for b in map(_user_block, content) if b]
                if blocks:
                    add("user", blocks)
            elif content.strip():
                add("user", [{"type": "text", "text": content}])
    return "\n\n".join(system), out


def _user_block(part: dict) -> dict | None:
    """An OpenAI content part -> an Anthropic block (data-URL images only)."""
    if part.get("type") == "text":
        return {"type": "text", "text": part["text"]} if (part.get("text") or "").strip() else None
    if part.get("type") == "image_url":
        url = (part.get("image_url") or {}).get("url") or ""
        head, _, data = url.partition(",")
        if head.startswith("data:") and data:
            media = head[5:].split(";")[0] or "image/jpeg"
            return {"type": "image", "source": {"type": "base64", "media_type": media,
                                                "data": data}}
    return None


def _unreachable(e: Exception) -> bool:
    """Worth answering locally instead: no connection, API down, bad key."""
    return isinstance(e, (anthropic.APIConnectionError, anthropic.AuthenticationError,
                          anthropic.InternalServerError))


class ClaudeLLM:
    name = "claude"

    def __init__(self, client: anthropic.Anthropic, model: str = CLAUDE_MODEL,
                 effort: str = "low", fallback: Callable[[], Any] | None = None):
        self.client = client
        self.model = model
        self.effort = effort
        self.fallback = fallback
        # Which model actually answered the last call ("claude" or the
        # local fallback's name).
        self.used = "claude"

    def complete(self, messages: list[dict], *, tools: list[dict] | None = None,
                 think: bool | str = False, max_tokens: int | None = None,
                 response_format: dict | None = None, effort: str | None = None,
                 **_ignored) -> Reply:
        system, msgs = _messages(messages)
        output_config: dict = {"effort": effort or self.effort}
        if response_format and response_format.get("type") == "json_schema":
            output_config["format"] = {"type": "json_schema",
                                       "schema": response_format["json_schema"]["schema"]}
        kw: dict = {}
        if tools:
            kw["tools"] = _tools(tools)
        if system:
            kw["system"] = system
        if self.model in FALLBACK_MODELS:
            kw.update(betas=["server-side-fallback-2026-07-01"], fallbacks="default")
        try:
            resp = self.client.beta.messages.create(
                model=self.model, max_tokens=max(max_tokens or 0, MAX_TOKENS),
                messages=msgs, output_config=output_config, **kw)
        except Exception as e:  # noqa: BLE001
            if self.fallback and _unreachable(e):
                local = self.fallback()
                self.used = local.name
                plain = [{k: v for k, v in m.items() if k != "_claude"} for m in messages]
                return local.complete(plain, tools=tools, think=think, max_tokens=max_tokens,
                                      response_format=response_format)
            raise LocalLLMError(f"Claude: {e}") from e
        self.used = "claude"
        if resp.stop_reason == "refusal":
            raise LocalLLMError("Claude recusou o pedido")
        text = "\n".join(b.text for b in resp.content if b.type == "text").strip()
        calls = [ToolCall(name=b.name, arguments=dict(b.input or {}), id=b.id)
                 for b in resp.content if b.type == "tool_use"]
        if resp.stop_reason == "max_tokens" and not calls:
            raise LocalLLMError("Resposta do Claude cortada (max_tokens)")
        return Reply(content=text, tool_calls=calls, raw={
            "input_tokens": resp.usage.input_tokens,
            "claude_content": [b.model_dump(mode="json", exclude_none=True)
                               for b in resp.content]})

    def is_up(self) -> bool:
        return True
