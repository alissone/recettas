-- Alexa as one more way into the assistant chat (on top of 047-062).
--
-- The Alexa skill (C:\dev\AlexaCompras, AWS Lambda) sends everything the
-- user said as one text. It doesn't talk to the PC: it drops the text into
-- an assistant chat here and waits for the answer, so the PC worker
-- (transcriber/worker.py) needs no open port, the same outbound-only design
-- as the app. The worker answers it like any other assistant message (same
-- model, same tools), in a spoken style.
--
-- Each Alexa session becomes one bot chat of kind 'alexa' (alexa_session =
-- Alexa's sessionId), so a follow-up in the same conversation keeps its
-- history, and the conversation shows up in the app's Chat tab.
--
-- The Lambda only holds an alexa_tokens token and the anon key; the
-- functions below are its only way in:
--   alexa_ask(token, session, device, text) -> {message_id, pc_online}
--   alexa_reply(token, message_id)          -> {status, reply, error}
--   alexa_pending(token)                    -> replies that arrived after
--                                              Alexa stopped waiting
--
-- Make the token once in the SQL editor, then put it in the Lambda's
-- ALEXA_TOKEN environment variable:
--   insert into public.alexa_tokens (user_id)
--   select id from public.profiles where email = '<your e-mail>'
--   returning token;
-- Deleting the row revokes it.

alter table public.bot_chats
  add column if not exists alexa_session text,
  add column if not exists alexa_device text,
  -- Newest reply Alexa has already said (or the worker announced); later
  -- ones are read out by alexa_pending.
  add column if not exists alexa_spoken_at timestamptz;

create index if not exists bot_chats_alexa_idx
  on public.bot_chats (user_id, alexa_session) where kind = 'alexa';

create table public.alexa_tokens (
  token uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade not null,
  label text,
  created_at timestamptz default now()
);

alter table public.alexa_tokens enable row level security;

create policy "Users can view their own alexa tokens"
  on public.alexa_tokens for select
  using (auth.uid() = user_id);

create policy "Users can delete their own alexa tokens"
  on public.alexa_tokens for delete
  using (auth.uid() = user_id);


create or replace function public.alexa_ask(
  p_token uuid,
  p_session text,
  p_device text,
  p_text text
)
returns json
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_user uuid;
  v_chat uuid;
  v_msg uuid;
  v_online boolean;
begin
  select user_id into v_user from public.alexa_tokens where token = p_token;
  if v_user is null then
    raise exception 'invalid alexa token' using errcode = '28000';
  end if;
  if coalesce(btrim(p_text), '') = '' then
    raise exception 'empty text' using errcode = '22023';
  end if;

  select id into v_chat
    from public.bot_chats
   where user_id = v_user and kind = 'alexa' and alexa_session = p_session
   limit 1;
  if v_chat is null then
    insert into public.bot_chats (user_id, kind, alexa_session, alexa_device)
    values (v_user, 'alexa', p_session, p_device)
    returning id into v_chat;
  elsif p_device is not null then
    update public.bot_chats set alexa_device = p_device where id = v_chat;
  end if;

  insert into public.bot_messages (chat_id, user_id, role, content, status)
  values (v_chat, v_user, 'user', left(btrim(p_text), 2000), 'requested')
  returning id into v_msg;

  select coalesce(bool_or(last_seen > now() - interval '2 minutes'), false)
    into v_online
    from public.worker_heartbeats;

  return json_build_object('message_id', v_msg, 'pc_online', v_online);
end;
$$;


create or replace function public.alexa_reply(
  p_token uuid,
  p_message uuid
)
returns json
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_user uuid;
  v_msg public.bot_messages;
  v_reply public.bot_messages;
begin
  select user_id into v_user from public.alexa_tokens where token = p_token;
  if v_user is null then
    raise exception 'invalid alexa token' using errcode = '28000';
  end if;

  select * into v_msg from public.bot_messages
   where id = p_message and user_id = v_user and role = 'user';
  if v_msg.id is null then
    return json_build_object('status', 'missing');
  end if;
  if v_msg.status is distinct from 'done' then
    return json_build_object('status', v_msg.status, 'error', v_msg.error_message);
  end if;

  select * into v_reply from public.bot_messages
   where chat_id = v_msg.chat_id and role = 'assistant'
     and created_at >= v_msg.created_at
   order by created_at
   limit 1;
  if v_reply.id is null then
    -- Done but the reply row isn't visible yet: ask again.
    return json_build_object('status', 'processing');
  end if;

  update public.bot_chats
     set alexa_spoken_at = greatest(coalesce(alexa_spoken_at, v_reply.created_at),
                                    v_reply.created_at)
   where id = v_msg.chat_id;

  return json_build_object('status', 'done', 'reply', v_reply.content);
end;
$$;


-- Answers that came after Alexa gave up waiting (the PC was slow or off),
-- from the last few hours, oldest first; marked as said.
create or replace function public.alexa_pending(p_token uuid)
returns table (reply text, asked text, created_at timestamptz)
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_user uuid;
begin
  select t.user_id into v_user from public.alexa_tokens t where t.token = p_token;
  if v_user is null then
    raise exception 'invalid alexa token' using errcode = '28000';
  end if;

  return query
    with late as (
      select m.chat_id, m.content, m.created_at
        from public.bot_messages m
        join public.bot_chats c on c.id = m.chat_id
       where c.user_id = v_user and c.kind = 'alexa'
         and m.role = 'assistant'
         and m.created_at > coalesce(c.alexa_spoken_at, c.created_at)
         and m.created_at > now() - interval '6 hours'
       order by m.created_at
       limit 3
    ), marked as (
      update public.bot_chats c
         set alexa_spoken_at = l.last_at
        from (select late.chat_id, max(late.created_at) as last_at
                from late group by late.chat_id) l
       where c.id = l.chat_id
    )
    select l.content,
           (select u.content from public.bot_messages u
             where u.chat_id = l.chat_id and u.role = 'user' and u.created_at <= l.created_at
             order by u.created_at desc limit 1),
           l.created_at
      from late l
     order by l.created_at;
end;
$$;

revoke all on function public.alexa_ask(uuid, text, text, text) from public;
revoke all on function public.alexa_reply(uuid, uuid) from public;
revoke all on function public.alexa_pending(uuid) from public;
grant execute on function public.alexa_ask(uuid, text, text, text) to anon, authenticated;
grant execute on function public.alexa_reply(uuid, uuid) to anon, authenticated;
grant execute on function public.alexa_pending(uuid) to anon, authenticated;
