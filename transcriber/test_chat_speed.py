"""Offline tests. No database, model or user actions required."""
import json
import unittest
from datetime import datetime
from unittest.mock import Mock, patch

import bot_chat
import bot_tools
import locallm


class ChatSpeed(unittest.TestCase):
    def test_cache_prefix(self):
        turns = [dict(role="user", content="minhas tarefas", created_at="2026-12-30T11:12:00Z")]
        before = bot_chat.build_messages(turns, datetime(2026, 12, 30), available={"get_todos"})
        turns[0]["status"] = "done"
        turns.extend([dict(role="assistant", content="ok"),
                      dict(role="user", content="e agora?", created_at="2026-12-31T12:00:00Z")])
        after = bot_chat.build_messages(turns, datetime(2026, 12, 31), available={"get_todos"})
        self.assertEqual(before, after[:2])
        self.assertIn("get_todos", before[1]["content"])
        self.assertNotIn("2026", before[0]["content"])

    def test_shortcut(self):
        model = Mock(name="model")
        model.name = "qwen3.8-flash-next"
        action = Mock(return_value="Feito")
        ctx = bot_tools.ToolContext(act=action)
        msg = dict(role="user", content="Adiciona leite na lista de compras.")
        self.assertEqual(bot_chat.answer(model, [msg], ctx=ctx), "Feito")
        action.assert_called_once_with("add_shopping_items", {"items": ["Leite"], "confidence": 1.0})
        model.complete.assert_not_called()
        for phrase in ["Nao adiciona leite na lista de compras", "Adiciona leite na lista de compras?",
                       "Adiciona leite e ovos na lista de compras"]:
            self.assertIsNone(bot_chat.quick_shopping(dict(content=phrase)))
        self.assertIsNone(bot_chat.quick_shopping(dict(msg, context="data")))

    def run_loop(self, final):
        """A model that only repeats the same read, then `final` once stopped."""
        call = locallm.ToolCall("get_todos", {"limit": 100})
        model = Mock()
        model.name = "qwen3.8-flash-next"
        model.complete.side_effect = (
            [locallm.Reply("", [call])] * (1 + bot_chat.STUCK_ROUNDS) + [final])
        todos = Mock(return_value="1. Pagar a luz")
        text = bot_chat.answer(model, [dict(role="user", content="minhas tarefas")],
                               ctx=bot_tools.ToolContext(get_todos=todos))
        todos.assert_called_once()  # repeats aren't run again
        self.assertTrue(model.complete.call_args.kwargs["tools"])
        return text

    def test_last_round(self):
        raw = "<tool_call>\n<function=get_todos>\n</function>\n</tool_call>"
        self.assertEqual(self.run_loop(locallm.Reply("Pronto")), "Pronto")
        self.assertEqual(self.run_loop(locallm.Reply("Pronto\n" + raw)), "Pronto")
        self.assertEqual(self.run_loop(locallm.Reply(raw)), bot_chat.OUT_OF_ROUNDS)
        again = locallm.Reply("", [locallm.ToolCall("get_todos", {})])
        self.assertEqual(self.run_loop(again), bot_chat.OUT_OF_ROUNDS)

    @patch.object(bot_chat, "BOT_THINK", "")
    def test_adaptive(self):
        model = "qwen3.8-flash-next"
        self.assertEqual(bot_chat.chat_effort(model, "Planeje a semana", False), "high")
        self.assertFalse(bot_chat.chat_effort(model, "Planeje a semana", True))
        self.assertFalse(bot_chat.chat_effort(model, "Oi", False))

    def test_stream(self):
        def frame(delta, reason=None):
            return b"data: " + json.dumps(dict(choices=[dict(delta=delta, finish_reason=reason)])).encode()
        seen = []
        result = locallm._stream_result([
            b": heartbeat", frame(dict(reasoning_content="private")),
            frame(dict(content="Hel")), frame(dict(content="lo"), "stop"), b"data: [DONE]"], seen.append)
        self.assertEqual(seen, ["Hel", "Hello"])
        self.assertEqual(result["choices"][0]["message"]["content"], "Hello")
        with self.assertRaises(locallm.LocalLLMError):
            locallm._stream_result([frame(dict(content="truncated"))], seen.append)
        seen.clear()
        result = locallm._stream_result([
            frame(dict(tool_calls=[dict(index=0, id="a", function=dict(name="get_todos", arguments="{"))])),
            frame(dict(tool_calls=[dict(index=0, function=dict(arguments="}"))]), "tool_calls")], seen.append)
        self.assertFalse(seen)
        self.assertEqual(result["choices"][0]["message"]["tool_calls"][0]["function"]["arguments"], "{}")


class WorkerSpeed(unittest.IsolatedAsyncioTestCase):
    async def test_voice_publishes_text_before_audio(self):
        import asyncio
        import worker
        from types import SimpleNamespace
        from unittest.mock import AsyncMock
        events = []

        class Query:
            def __init__(self, table):
                self.table = table
                self.value = None

            def eq(self, *args):
                return self

            select = eq

            def update(self, value):
                self.value = value
                return self

            insert = update

            async def execute(self):
                if self.value is not None:
                    events.append(self.value)
                return SimpleNamespace(data=[] if self.table == "purchase_categories" else [dict(id="abc")])

        sb = SimpleNamespace(table=Query)
        msg = dict(id="abc", role="user", content="Oi", chat_id="c", audio_path="a",
                   created_at="2026-12-30T18:00:00Z")
        model = "qwen3.8-flash-next"
        def answer(*args):
            args[-1]("Hello")
            return "Hello there"

        with patch.multiple(worker,
                bot_chat_settings=AsyncMock(return_value=dict(user_id="u")),
                assistant_model=AsyncMock(return_value=model),
                target_list=AsyncMock(return_value="u"),
                assistant_llm=AsyncMock(return_value=(object(), model)),
                load_chat_photos=AsyncMock(return_value={}),
                bot_history=AsyncMock(return_value=SimpleNamespace(data=[msg])),
                fetch_habits=AsyncMock(), name_new_chat=AsyncMock(),
                speak_reply=AsyncMock(return_value=dict(audio_path="output.m4a"))), \
                patch.object(worker.bot_notes, "context_for", AsyncMock(return_value=None)), \
                patch.object(bot_chat, "answer", answer):
            await worker.answer_bot_message(sb, msg)
            await asyncio.gather(*worker._audio_tasks)
            worker.fetch_habits.assert_not_awaited()
        self.assertEqual(events[-3]["content"], "Hello there")
        self.assertNotIn("audio_path", events[-3])
        self.assertEqual(events[-2]["status"], "done")
        self.assertIsNone(events[-2]["error_message"])
        self.assertEqual(events[-1]["audio_path"], "output.m4a")


if __name__ == "__main__":
    unittest.main()
