-- One model for the whole assistant, and actions from the chat
-- (on top of 047-049).
--
-- profiles.assistant_model: the model picked in the assistant chat
-- (Modelo do assistente). transcriber/worker.py uses it for everything
-- that calls an LLM: chat replies, the voice-note assistant (Gastos,
-- Compras, Afazeres...), the Resumir / Lista de compras / Lançar gastos /
-- Cozinha buttons and recruiter replies. Values: 'claude' (Anthropic API)
-- or a C:\dev\locallama model (qwen3.5-9b, gemma4-12b, qwen3.6-35b-a3b,
-- qwen3.8-27b, qwen3.8-flash-next). Null = the worker's default (9B). If a
-- local model won't start, or Claude can't be reached, the 9B answers.
alter table public.profiles add column assistant_model text;

-- bot_messages.actions: what a reply did through the chat tools, as
-- [{id, tool, args, summary, status: done|undone|error, rows: [{table, id}]}]
-- (same shape as voice_notes.agent_actions). The app undoes an action by
-- deleting its rows and marking it 'undone' on the reply.
alter table public.bot_messages add column actions jsonb;

-- The app may now update its replies too (only to mark actions undone;
-- inserting replies stays worker-only).
create policy "Users update actions on their bot replies"
  on public.bot_messages for update
  using (auth.uid() = user_id and role = 'assistant')
  with check (auth.uid() = user_id and role = 'assistant');
