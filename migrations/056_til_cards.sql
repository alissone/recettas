-- TIL (Mais > TIL, or the "TIL" button when editing a to-do): a fun fact
-- turned into a shareable picture. The app inserts a row with
-- status = 'requested'; the PC worker (transcriber/worker.py, til_task)
-- translates `text` into `target_lang` with the local Qwen (or Claude) and,
-- when `want_note` is set, writes a Community-Notes-style context note.
-- Same flow as job_replies: requested -> processing -> done | error.
-- The app shows the original while nothing comes back (PC off).
create table public.til_cards (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade not null,
  text text not null,
  -- 'pt', 'en', 'es'; null = keep the original language.
  target_lang text,
  want_note boolean not null default false,
  -- Who answers: 'qwen' (local, default) or 'claude'.
  model text not null default 'qwen',
  status text not null default 'requested'
    check (status in ('requested', 'processing', 'done', 'error')),
  translation text,
  note text,
  -- Language the model says `text` is in ('pt', 'en', 'es', ...).
  source_lang text,
  -- Model that actually answered.
  model_used text,
  -- Look picked in the app, so a card reopens the same.
  theme text,
  todo_id uuid,
  error_message text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index til_cards_user_created_idx
  on public.til_cards (user_id, created_at desc);

alter table public.til_cards enable row level security;

create policy "Users can view their own til cards"
  on public.til_cards for select
  using (auth.uid() = user_id);

create policy "Users can create their own til cards"
  on public.til_cards for insert
  with check (auth.uid() = user_id);

create policy "Users can update their own til cards"
  on public.til_cards for update
  using (auth.uid() = user_id);

create policy "Users can delete their own til cards"
  on public.til_cards for delete
  using (auth.uid() = user_id);

-- The worker wakes on inserts/updates; the app watches its rows live.
alter publication supabase_realtime add table public.til_cards;
