-- Documents and slide decks made by the assistant (on top of 047-051).
--
-- transcriber/bot_files.py writes the source on the PC (a document-format
-- .md in C:\dev\Guides, or a slides .json in C:\dev\Slides\decks\...),
-- builds it (HTML + PDF, or the slide PDF), uploads the outputs to the
-- private bot-files bucket and attaches them to the reply.
--
-- bot_files: one row per file the assistant made, so it remembers where
-- the source lives and can edit and rebuild it later ("muda o slide 3").
--   kind: 'document' | 'slides'
--   source_path: the .md / .json on the PC
--   outputs: {"html": "C:\...", "pdf": "C:\..."} on the PC
--   storage: {"html": "<uid>/<file id>/x.html", "pdf": ...} in bot-files
create table public.bot_files (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null,
  chat_id uuid references public.bot_chats(id) on delete set null,
  kind text not null check (kind in ('document', 'slides')),
  title text not null,
  source_path text not null,
  outputs jsonb not null default '{}'::jsonb,
  storage jsonb not null default '{}'::jsonb,
  version integer not null default 1,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index bot_files_user_idx on public.bot_files (user_id, updated_at desc);

alter table public.bot_files enable row level security;

create policy "Users read their assistant files"
  on public.bot_files for select
  using (auth.uid() = user_id);

-- bot_messages.attachments: files a reply carries,
-- [{file_id, kind: 'document'|'slides', format: 'pdf'|'html'|'json',
--   name, path (in bot-files), version}]
alter table public.bot_messages add column attachments jsonb;

-- Private bucket; each user's folder is theirs (the worker uses the
-- service role). HTML documents embed their fonts, so allow some room.
insert into storage.buckets (id, name, public, file_size_limit)
values ('bot-files', 'bot-files', false, 52428800)
on conflict (id) do nothing;

create policy "Users read their assistant files in storage"
  on storage.objects for select
  using (
    bucket_id = 'bot-files'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "Users delete their assistant files in storage"
  on storage.objects for delete
  using (
    bucket_id = 'bot-files'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
