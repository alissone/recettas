-- Home Screen / Lock Screen widget (ios/TodoWidget).
--
-- The widget is a separate process and can't see the app's SQLite cache
-- or its Supabase session: sharing either needs an App Group or Keychain
-- Sharing, and a free personal team can enable neither. So the widget
-- asks the server itself, with a per-account "widget code" the app hands
-- out (Afazeres > ⋮ > Widget) and the user pastes into the widget's
-- settings once.
--
-- The code only reads: widget_todos returns the first open todos, the
-- same ones at the top of the list. Generating a new code from the app
-- revokes the old one.

create table public.widget_tokens (
  token uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade not null,
  created_at timestamptz default now()
);

create unique index widget_tokens_user_idx on public.widget_tokens (user_id);

alter table public.widget_tokens enable row level security;

create policy "Users can view their own widget token"
  on public.widget_tokens for select
  using (auth.uid() = user_id);

create policy "Users can create their own widget token"
  on public.widget_tokens for insert
  with check (auth.uid() = user_id);

create policy "Users can delete their own widget token"
  on public.widget_tokens for delete
  using (auth.uid() = user_id);

-- Open todos in list order (TodoRepository.getTodos): "@today" pins
-- first, then the manual order. p_today is the widget's local date,
-- since "today" is the phone's, not the server's.
create or replace function public.widget_todos(
  p_token uuid,
  p_today date,
  p_limit int default 12
)
returns table (id uuid, title text, today boolean)
language sql
stable
security definer
set search_path = public
as $$
  select t.id, t.title, coalesce(t.today_on = p_today, false)
    from public.todos t
    join public.widget_tokens w on w.token = p_token
   where (t.user_id = w.user_id or w.user_id = any(t.assignee_ids))
     and not t.is_archived
     and not t.is_completed
   order by coalesce(t.today_on = p_today, false) desc,
            t.sort_order asc,
            t.created_at desc
   limit least(greatest(p_limit, 1), 30);
$$;

revoke all on function public.widget_todos(uuid, date, int) from public;
grant execute on function public.widget_todos(uuid, date, int)
  to anon, authenticated;
