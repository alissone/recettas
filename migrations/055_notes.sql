-- Notes: Obsidian-like quick notes in the "document format" subset
-- (C:\dev\document\LANGUAGE.md): Markdown plus ::: callouts, pills,
-- ==highlights== and [[wikilinks]], previewed in Dart by
-- lib/widgets/note_markdown.dart.
--
-- Starred notes are what the assistant searches (transcriber/bot_notes.py)
-- and cites as [Title](note:<id>#s<section>) links that open the note.
--
-- kind = 'document' is reserved for full documents built on the PC by the
-- document tool (not implemented yet); quick notes are 'quick'.
create table public.notes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  title text not null default '',
  body text not null default '',
  kind text not null default 'quick' check (kind in ('quick', 'document')),
  starred boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index notes_user_updated_idx on public.notes (user_id, updated_at desc);
create index notes_user_starred_idx on public.notes (user_id) where starred;

alter table public.notes enable row level security;

create policy "Users can view their own notes"
  on public.notes for select using (auth.uid() = user_id);

create policy "Users can create their own notes"
  on public.notes for insert with check (auth.uid() = user_id);

create policy "Users can update their own notes"
  on public.notes for update using (auth.uid() = user_id);

create policy "Users can delete their own notes"
  on public.notes for delete using (auth.uid() = user_id);

-- The list updates live across devices, and when the assistant saves one.
alter publication supabase_realtime add table public.notes;
