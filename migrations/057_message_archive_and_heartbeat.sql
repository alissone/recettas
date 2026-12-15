-- 1) "Apagar mensagem" in the chats only archives: the row stays, with
--    archived_at set, and the app hides it.
--    - bot_messages: any message of the user's own assistant chat (their
--      questions and the replies). The worker leaves archived messages out
--      of the history it sends to the model, and a question archived while
--      waiting is cancelled.
--    - chat_messages: only the sender can archive, and it disappears for
--      both people.
--    Both go through a function, because the app has no update policy on
--    assistant replies nor on chat_messages.
-- 2) worker_heartbeats: the PC worker (transcriber/worker.py) stamps its
--    row every ~30 s, so the app can tell whether the PC is online before
--    sending something only the PC can answer.

alter table public.bot_messages add column if not exists archived_at timestamptz;
alter table public.chat_messages add column if not exists archived_at timestamptz;

-- The newest visible message is what the inbox previews.
create or replace function public.refresh_bot_chat_preview(p_chat_id uuid)
returns void
language sql
security definer
set search_path = public
as $$
  update public.bot_chats
     set (last_message, last_message_at, last_role) = (
           select content, created_at, role
             from public.bot_messages
            where chat_id = p_chat_id and archived_at is null
            order by created_at desc
            limit 1),
         updated_at = now()
   where id = p_chat_id;
$$;

create or replace function public.refresh_chat_room_preview(p_room_id uuid)
returns void
language sql
security definer
set search_path = public
as $$
  update public.chat_rooms
     set (last_message, last_message_at, last_sender_email) = (
           select content, created_at, sender_email
             from public.chat_messages
            where room_id = p_room_id and archived_at is null
            order by created_at desc
            limit 1),
         updated_at = now()
   where id = p_room_id;
$$;

revoke execute on function public.refresh_bot_chat_preview(uuid) from public, anon, authenticated;
revoke execute on function public.refresh_chat_room_preview(uuid) from public, anon, authenticated;

create or replace function public.archive_bot_message(message_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_chat uuid;
begin
  update public.bot_messages
     set archived_at = now(),
         -- Still waiting for an answer: stop waiting.
         status = case when status in ('requested', 'processing')
                       then 'error' else status end,
         error_message = case when status in ('requested', 'processing')
                              then 'Cancelado' else error_message end,
         updated_at = now()
   where id = message_id
     and user_id = auth.uid()
     and archived_at is null
  returning chat_id into v_chat;
  if v_chat is null then
    raise exception 'Mensagem não encontrada';
  end if;
  perform public.refresh_bot_chat_preview(v_chat);
end;
$$;

create or replace function public.archive_chat_message(message_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room uuid;
begin
  update public.chat_messages
     set archived_at = now()
   where id = message_id
     and sender_id = auth.uid()
     and archived_at is null
  returning room_id into v_room;
  if v_room is null then
    raise exception 'Só dá para apagar as suas próprias mensagens';
  end if;
  perform public.refresh_chat_room_preview(v_room);
end;
$$;

grant execute on function public.archive_bot_message(uuid) to authenticated;
grant execute on function public.archive_chat_message(uuid) to authenticated;

-- PC status. One row per worker; written with the service role.
create table if not exists public.worker_heartbeats (
  name text primary key,
  last_seen timestamptz not null default now(),
  -- e.g. {"busy": "chat", "model": "qwen4-35b-a3b"}; informational only.
  info jsonb
);

alter table public.worker_heartbeats enable row level security;

create policy "Signed-in users read worker heartbeats"
  on public.worker_heartbeats for select
  to authenticated
  using (true);
