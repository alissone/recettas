-- Model choice in the assistant chat (on top of 047/048).
--
-- bot_chats.model: which C:\dev\locallama model answers this chat
-- (qwen3.5-9b, gemma4-12b, qwen3.6-35b-a3b, qwen3.8-27b,
-- qwen3.8-flash-next). Null or unknown = the worker's default (9B); if the
-- chosen one won't start on the PC, the worker falls back to the 9B too.
-- bot_messages.model: the model that actually wrote a reply, shown under it.
alter table public.bot_chats add column model text;
alter table public.bot_messages add column model text;
