"""Offline tests of the chat's bulk todo tools. No database or model."""
import unittest
from datetime import date
from types import SimpleNamespace
from unittest.mock import Mock

import bot_chat
import bot_data
import bot_tools
import locallm

TODAY = date(2027, 1, 1)


class FakeTodos:
    """Just enough of the Supabase client for the todos table."""

    def __init__(self, rows):
        self.rows = rows

    def table(self, _name):
        return Query(self.rows)


class Query:
    def __init__(self, rows):
        self.rows, self.tests, self.values = rows, [], None

    def select(self, _columns):
        return self

    def or_(self, _filter):
        return self

    def update(self, values):
        self.values = values
        return self

    def eq(self, key, value):
        self.tests.append(lambda r: r.get(key) == value)
        return self

    def in_(self, key, values):
        self.tests.append(lambda r: r.get(key) in values)
        return self

    async def execute(self):
        hits = [r for r in self.rows if all(t(r) for t in self.tests)]
        if self.values is not None:
            for r in hits:
                r.update(self.values)
        return SimpleNamespace(data=[dict(r) for r in hits])


def todo(n, title, **more):
    return {"id": f"{n:06x}00-0000-0000-0000-000000000000", "user_id": "u", "title": title,
            "sort_order": n, "today_on": None, "is_completed": False, "completed_at": None,
            "is_archived": False, **more}


class EditedTitle(unittest.TestCase):
    def edit(self, title, **args):
        return bot_data.edited_title(title, args, TODAY)

    def test_text(self):
        self.assertEqual(self.edit("Velho\nnota", text="Novo"), "Novo\nnota")
        self.assertEqual(self.edit("Velho\nnota", text="Novo\noutra"), "Novo\noutra")
        self.assertEqual(self.edit("A\nnota", add_notes="mais"), "A\nnota\nmais")
        self.assertEqual(self.edit("A\nnota", notes=""), "A")

    def test_urgency_is_kept(self):
        self.assertEqual(self.edit("Enviar!!", add_notes="hoje"), "Enviar\nhoje!!")
        self.assertEqual(self.edit("Enviar!!", urgency=0), "Enviar")

    def test_date(self):
        event = self.edit("Levar cabo!\nazul", date="2027-01-05", start="9:30")
        self.assertEqual(event, "---\ntype: event\ntitle: Levar cabo!\ndate: 2027-01-05\n"
                                "start: 09:30\n---\nazul")
        moved = self.edit(event, date="2027-02-09")
        self.assertIn("date: 2027-02-09", moved)
        self.assertIn("start: 09:30", moved)
        self.assertEqual(self.edit(event, date="none"), "Levar cabo\nazul!")
        for bad in (dict(date="2026-12-01"), dict(date="xyz"), dict(start="10:00")):
            with self.assertRaises(ValueError):
                self.edit("A", **bad)

    def test_merge_keeps_everything(self):
        merged = bot_data.merged_title(
            ["Cozinhar inhame\nreceita 1", "cozinhar inhame\nreceita 2!!", "Comprar inhame"],
            "", "", TODAY)
        self.assertEqual(merged, "Cozinhar inhame\nreceita 1\nreceita 2\nComprar inhame!!")
        named = bot_data.merged_title(["Um\na", "Dois"], "Tudo", "", TODAY)
        self.assertEqual(named, "Tudo\na\nUm\nDois")


class Batch(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.rows = [todo(n, f"Tarefa {n}") for n in range(1, 21)]
        self.sb = FakeTodos(self.rows)
        self.before = [dict(r) for r in self.rows]

    async def undo_all(self, actions):
        for a in reversed(actions):
            await bot_data.undo(self.sb, a)
        keys = ("title", "is_archived", "is_completed", "today_on", "sort_order")
        self.assertEqual([[r[k] for k in keys] for r in self.rows],
                         [[r[k] for k in keys] for r in self.before])

    async def test_twenty_edits(self):
        changes = [{"todo": bot_tools.todo_ref(r), "add_notes": "x"} for r in self.rows[:17]]
        changes += [{"todo": "Tarefa 18", "action": "archive"},
                    {"todo": "#000013", "action": "complete"},
                    {"todo": "#000014", "action": "pin", "text": "Vinte"}]
        actions = []
        text = await bot_data.edit_todos(self.sb, "u", {"changes": changes}, actions)
        self.assertTrue(text.startswith("Feito (20)"), text)
        self.assertEqual(len(actions), 20)
        self.assertEqual(self.rows[0]["title"], "Tarefa 1\nx")
        self.assertTrue(self.rows[17]["is_archived"])
        self.assertTrue(self.rows[18]["is_completed"])
        self.assertEqual(self.rows[19]["title"], "Vinte")
        await self.undo_all(actions)

    async def test_failure_does_not_stop_the_rest(self):
        actions = []
        text = await bot_data.edit_todos(self.sb, "u", {"changes": [
            {"todo": "não existe", "text": "a"}, {"todo": "#000001", "text": "Novo"}]}, actions)
        self.assertIn("Feito (1)", text)
        self.assertIn("NÃO feito (1)", text)
        self.assertEqual(len(actions), 1)

    async def test_merge(self):
        actions = []
        text = await bot_data.merge_todos(self.sb, "u", {"groups": [
            {"todos": ["#000001", "#000002", "#000003"]}, {"todos": ["#000004"]}]}, actions)
        self.assertIn("Feito (1)", text)
        self.assertIn("NÃO feito (1)", text)
        self.assertEqual(self.rows[0]["title"], "Tarefa 1\nTarefa 2\nTarefa 3")
        self.assertEqual([r["is_archived"] for r in self.rows[:4]], [False, True, True, False])
        await self.undo_all(actions)


class Reading(unittest.TestCase):
    def setUp(self):
        self.rows = [todo(n, f"Tarefa {n}") for n in range(1, 251)]

    def test_pages_cover_the_list(self):
        pages = [bot_tools.todos_text(self.rows, {}, limit=100, page=p, refs=True)
                 for p in (1, 2, 3)]
        for r in self.rows:
            self.assertEqual(sum(bot_tools.todo_ref(r) + " " in p for p in pages), 1)
        self.assertIn("page=2", pages[0])
        self.assertNotIn("page=4", pages[2])

    def test_search_and_numbers(self):
        rows = [todo(1, "Chá de bebê"), todo(2, "Almoço\nna cachoeira")]
        text = bot_tools.search_todos(rows, {}, ["cha de bebe", "cachoeira", "xyz"], TODAY)
        self.assertIn("#000001 Chá", text)
        self.assertIn("#000002 Almoço", text)
        self.assertIn("'xyz': nada", text)
        ids = [rows[1]["id"], "gone"]
        text = bot_tools.numbered_todos(rows, {}, ids, [1, 2, 3], TODAY)
        self.assertIn("1 = #000002", text)
        self.assertIn("2 = já", text)
        self.assertIn("3 = não existe", text)
        self.assertEqual(bot_tools.as_numbers(["66/67", "72-74", 9]), [66, 67, 72, 73, 74, 9])


class Loop(unittest.TestCase):
    request = [dict(role="user", content=(
        "Anota pra mandar o app pra revisão quando chegar de reunião. "
        "Atualiza os 66/67 e junta os cards. O chá de bebê 37 mudou pra 9 de fevereiro, ajusta."))]
    promise = locallm.Reply("Vou fazer tudo o que dá com os códigos que já tenho.")

    def test_promise_before_and_after_lookup(self):
        read = locallm.Reply("", [locallm.ToolCall("get_todos", {"numbers": [37]})])
        args = {"changes": [{"todo": "#000037", "date": "2027-02-09"}]}
        write = locallm.Reply("", [locallm.ToolCall("edit_todos", args)])
        model = self.model([self.promise, read, self.promise, write, locallm.Reply("Ajustei o chá.")])
        ctx = bot_tools.ToolContext(get_todos=Mock(return_value="37 = #000037 Chá"),
                                    act=Mock(return_value="Feito (1): chá"))
        self.assertEqual(bot_chat.answer(model, self.request, ctx=ctx), "Ajustei o chá.")
        self.assertIn("Consulte get_todos", model.complete.call_args_list[0].args[0][1]["content"])
        ctx.act.assert_called_once_with("edit_todos", args)

    def test_no_progress_is_bounded(self):
        ctx = bot_tools.ToolContext(act=Mock())
        model = self.model([self.promise] * 3)
        self.assertEqual(bot_chat.answer(model, self.request, ctx=ctx), bot_chat.NO_TODO_CHANGES)
        question = "Quais cards devo juntar?"
        self.assertIn(question, bot_chat.answer(self.model([locallm.Reply(question)]),
                                               self.request, ctx=ctx))
        ctx.act.assert_not_called()

    def model(self, replies):
        model = Mock()
        model.name, model.via_queue = "qwen3.8-flash-next", True
        model.complete.side_effect = replies
        return model

    def test_many_rounds(self):
        calls = [locallm.Reply("", [locallm.ToolCall("edit_todos", {"changes": [i]})])
                 for i in range(20)]
        act = Mock(return_value="Feito (1):\n- x")
        text = bot_chat.answer(self.model(calls + [locallm.Reply("Tudo certo")]),
                               [dict(role="user", content="muda tudo")],
                               ctx=bot_tools.ToolContext(act=act))
        self.assertEqual(text, "Tudo certo")
        self.assertEqual(act.call_count, 20)

    def test_error_after_changes_keeps_them(self):
        call = locallm.Reply("", [locallm.ToolCall("edit_todos", {"changes": [1]})])
        ctx = bot_tools.ToolContext(act=Mock(return_value="Feito (1):\n- x"))
        asked = [dict(role="user", content="muda tudo")]
        boom = locallm.LocalLLMError("HTTP 500")
        self.assertEqual(bot_chat.answer(self.model([call, boom]), asked, ctx=ctx),
                         bot_chat.STOPPED_HALFWAY)
        with self.assertRaises(locallm.LocalLLMError):
            bot_chat.answer(self.model([boom]), asked, ctx=ctx)

    def test_old_reads_make_room(self):
        def read(n):
            return {"role": "tool", "content": "x" * 5000, "_read": True, "tool_call_id": str(n)}
        old, new = read(1), read(2)
        messages = [{"role": "user", "content": "oi"}, {"role": "assistant", "content": ""}, old,
                    {"role": "assistant", "content": ""}, new]
        seen = {"a": old, "b": new}
        bot_chat.drop_old_results(messages, 6000, seen)
        self.assertEqual(old["content"], bot_chat.OLD_RESULT)
        self.assertEqual(len(new["content"]), 5000)
        self.assertEqual(list(seen), ["b"])


if __name__ == "__main__":
    unittest.main()
