-- When a todo was archived ("deleted" in the app, see 007), for the
-- Afazeres stats screen and calendar.
--
-- Set by a trigger rather than by each client, so the app, the web build,
-- scripts/tasks.py and the assistant's tools (transcriber/bot_tools.py)
-- all get it without changes: archiving stamps it, unarchiving clears it.
-- Todos archived before this migration keep a null archived_at (the time
-- was never recorded).
alter table public.todos
  add column archived_at timestamptz;

create or replace function public.stamp_todo_archived_at()
returns trigger
language plpgsql
as $$
begin
  if new.is_archived and (tg_op = 'INSERT' or not coalesce(old.is_archived, false)) then
    new.archived_at := coalesce(new.archived_at, now());
  elsif not new.is_archived then
    new.archived_at := null;
  end if;
  return new;
end;
$$;

create trigger todos_stamp_archived_at
  before insert or update of is_archived on public.todos
  for each row execute function public.stamp_todo_archived_at();

-- Stats and calendar read ranges on these.
create index if not exists todos_user_created_idx
  on public.todos (user_id, created_at);
create index if not exists todos_user_completed_idx
  on public.todos (user_id, completed_at);
create index if not exists todos_user_archived_idx
  on public.todos (user_id, archived_at);
