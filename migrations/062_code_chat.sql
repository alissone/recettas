-- Claude Code from the app (Chat tab -> code button), on top of 047-051.
--
-- A bot chat of kind 'code' is not answered by the assistant: the PC
-- worker (transcriber/code_chat.py) runs `claude -p` (Claude Code,
-- headless) in the Recettas repo with each message and streams the reply
-- into one assistant message, updating it as Claude works. The chat keeps
-- one Claude Code session (claude_session), resumed on every message.
--
-- The chat's buttons are ordinary user messages whose `context` holds a
-- JSON op the worker runs itself (Claude never commits or deploys):
--   {"op": "commit", "message": "..."}   message null = Claude writes it;
--                                        git add -A, commit, push
--   {"op": "deploy"}                     scripts/build_web.py + firebase deploy
--   {"op": "rollback", "version": "..."} firebase hosting:clone <site>@<version> <site>:live
--
-- Who may use it: only the user whose e-mail is CODE_CHAT_EMAIL in
-- transcriber/.env. The worker writes that user into code_access at start
-- (and removes anyone else); the app reads its own row to show the button,
-- and the worker refuses code chats of anyone not in it.
--
-- web_deploys: what has been live on Firebase Hosting, newest last, for
-- the rollback list. The worker adds a row after each deploy and rollback,
-- and one for a deploy made elsewhere (devdash) when it notices the live
-- version changed. The live version is the newest row.

alter table public.bot_chats add column claude_session text;

create table public.code_access (
  user_id uuid primary key references public.profiles(id) on delete cascade
);

alter table public.code_access enable row level security;

create policy "Users see their own code access"
  on public.code_access for select
  using (auth.uid() = user_id);

create table public.web_deploys (
  id uuid default gen_random_uuid() primary key,
  version text not null,           -- Firebase Hosting version id
  source text not null check (source in ('app', 'rollback', 'outside')),
  commit_sha text,
  commit_subject text,
  dirty boolean not null default false,  -- built with uncommitted changes
  deployed_at timestamptz not null default now()
);

create index web_deploys_time_idx on public.web_deploys (deployed_at desc);

alter table public.web_deploys enable row level security;

create policy "Code users read deploys"
  on public.web_deploys for select
  using (exists (select 1 from public.code_access a where a.user_id = auth.uid()));
