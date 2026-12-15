-- Chat notifications through Discord webhooks (instead of APNs/FCM push).
--
-- A new message in a person-to-person chat (chat_messages) or a reply
-- from the assistant (bot_messages, role 'assistant') is copied to the
-- recipient's Discord webhook, with a link that opens that chat:
--   https://recettas-chat.web.app/abrir.html?chat=<room id>
--   https://recettas-chat.web.app/abrir.html?bot=<bot chat id>
-- web/abrir.html tries the installed app (recettas:// scheme) and falls
-- back to the web build.
--
-- Postgres posts the webhook itself (pg_net, asynchronous, after commit),
-- so it works with the PC worker off and never slows down or blocks the
-- insert: a failure only leaves a row in net._http_response.
--
-- One row per user who wants notifications. Each row has its own webhook,
-- so two people can share one channel now and get separate channels
-- later by changing only their webhook_url. The URL is a secret: the
-- table has RLS on and no policies, so only the SQL editor and the
-- service role can read or change it. The rows are NOT in this file:
-- see scripts/discord_targets.local.sql (git-ignored).

create extension if not exists pg_net with schema extensions;

create table if not exists public.discord_notify (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  webhook_url text not null,
  -- Optional Discord user id (numbers only) to @-ping in the message.
  mention text,
  chats boolean not null default true,      -- person-to-person chats
  assistant boolean not null default true,  -- assistant replies
  enabled boolean not null default true,
  created_at timestamptz default now()
);

alter table public.discord_notify enable row level security;

-- Where the links in the messages point.
create or replace function public.discord_link(kind text, id uuid)
returns text
language sql
immutable
as $$
  select 'https://recettas-chat.web.app/abrir.html?' || kind || '=' || id::text;
$$;

-- Posts one message. Never raises: a broken webhook must not stop the
-- chat message from being saved.
create or replace function public.discord_post(
  target public.discord_notify, title text, content text, link text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  body text := coalesce(nullif(trim(content), ''), '(sem texto)');
  ping text := case when target.mention ~ '^\d+$'
                    then '<@' || target.mention || '> ' else '' end;
begin
  if length(body) > 1600 then
    body := left(body, 1600) || '…';
  end if;
  perform net.http_post(
    url := target.webhook_url,
    body := jsonb_build_object(
      'username', 'Recettas',
      'content', ping || title || E'\n> ' || replace(body, E'\n', E'\n> ')
                 || E'\n[Abrir no Recettas](' || link || ')',
      -- Only the recipient can be pinged: text like @everyone inside a
      -- message stays plain text.
      'allowed_mentions', jsonb_build_object(
        'parse', '[]'::jsonb,
        'users', case when ping = '' then '[]'::jsonb
                      else jsonb_build_array(target.mention) end),
      'flags', 4  -- no link preview card
    ),
    headers := '{"Content-Type": "application/json"}'::jsonb
  );
exception when others then
  raise warning 'discord_post failed: %', sqlerrm;
end;
$$;

-- Person-to-person chat: notify the other member, never the sender.
create or replace function public.notify_chat_message_discord()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  members text[];
  sender text;
  body text := new.content;
  t public.discord_notify;
begin
  select member_emails into members from chat_rooms where id = new.room_id;
  select coalesce(nullif(trim(display_name), ''), split_part(new.sender_email, '@', 1))
    into sender from profiles where id = new.sender_id;
  -- Attachments already carry "📎 name.pdf" as their content (038).
  sender := coalesce(sender, split_part(new.sender_email, '@', 1));

  for t in
    select d.* from discord_notify d join profiles p on p.id = d.user_id
     where d.enabled and d.chats
       and lower(p.email) = any(members)
       and lower(p.email) <> lower(new.sender_email)
  loop
    perform discord_post(t, '💬 **' || sender || '**', body,
                         discord_link('chat', new.room_id));
  end loop;
  return new;
exception when others then
  raise warning 'notify_chat_message_discord failed: %', sqlerrm;
  return new;
end;
$$;

drop trigger if exists chat_messages_discord on public.chat_messages;
create trigger chat_messages_discord
  after insert on public.chat_messages
  for each row execute function public.notify_chat_message_discord();

-- Assistant: notify the chat's owner of each reply (also the morning
-- briefing and "receipt saved" notes, which are assistant messages too).
create or replace function public.notify_bot_message_discord()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  chat_title text;
  body text := new.content;
  t public.discord_notify;
begin
  if new.role <> 'assistant' then
    return new;
  end if;
  select * into t from discord_notify
   where user_id = new.user_id and enabled and assistant;
  if not found then
    return new;
  end if;
  select title into chat_title from bot_chats where id = new.chat_id;
  perform discord_post(t, '🤖 **' || coalesce(chat_title, 'Assistente') || '**',
                       body, discord_link('bot', new.chat_id));
  return new;
exception when others then
  raise warning 'notify_bot_message_discord failed: %', sqlerrm;
  return new;
end;
$$;

drop trigger if exists bot_messages_discord on public.bot_messages;
create trigger bot_messages_discord
  after insert on public.bot_messages
  for each row execute function public.notify_bot_message_discord();
