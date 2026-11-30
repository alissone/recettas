-- Morning briefing and weekly todo review from the assistant
-- (on top of 047-050).
--
-- transcriber/worker.py posts these on its own as assistant messages in a
-- chat of kind 'briefing' ("Resumo do dia"), which it creates the first
-- time. The user answers there like in any assistant chat (the tools work:
-- "apaga o 2 e fixa o 4").
--
-- profiles.briefing_time: 'HH:MM' local time for the morning briefing
--   (today's todos and events, habits, last night's sleep, yesterday's
--   meetings, the news), spoken by Kokoro; null = off. Sent once a day,
--   up to 4 hours late if the PC was off at that time.
-- profiles.weekly_review: on Sundays, right after the briefing, a review
--   of the oldest open todos with a suggestion for each.
-- profiles.briefing_now: the app's "Enviar agora"; the worker sends a
--   briefing at once and clears it.
-- *_sent_on: the worker's bookkeeping, so nothing is sent twice.
alter table public.bot_chats add column kind text;

alter table public.profiles
  add column briefing_time text
    check (briefing_time is null or briefing_time ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'),
  add column weekly_review boolean not null default false,
  add column briefing_now boolean not null default false,
  add column briefing_sent_on date,
  add column review_sent_on date;
