-- Farmácia, second take (067): the stock belongs to each package (box,
-- bottle), which has its own QR label and place, and the house shares it.
--
-- Shared by the people in pharmacy_members: medicines, packages, stock and
-- doses. Still private to each account: health_events (symptoms, illnesses,
-- side effects).
--
-- user_id on the shared tables is the pharmacy's owner, whoever wrote the
-- row. To join: scan a label of that pharmacy (request_pharmacy_access),
-- then the owner accepts in the app.

-- 067's stock and doses are dropped, not converted: refuse if it was used.
do $$
begin
  if exists (select 1 from public.medications)
     or exists (select 1 from public.medication_stock_moves)
     or exists (select 1 from public.medication_doses) then
    raise exception 'A farmácia já tem dados: não rode a 068 sem convertê-los.';
  end if;
end $$;

drop table public.medication_doses;
drop table public.medication_stock_moves;

-- --- Who shares a pharmacy ---

create table public.pharmacy_members (
  id uuid default gen_random_uuid() primary key,
  owner_id uuid references public.profiles(id) on delete cascade not null,
  member_id uuid references public.profiles(id) on delete cascade not null,
  -- Copied when asking: the two can't read each other's profile.
  owner_name text not null,
  member_name text not null,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  created_at timestamptz not null default now(),
  unique (owner_id, member_id),
  check (owner_id <> member_id)
);

create index pharmacy_members_member_idx
  on public.pharmacy_members (member_id, status);

alter table public.pharmacy_members enable row level security;

create policy "Both sides can view a pharmacy membership"
  on public.pharmacy_members for select
  using (auth.uid() in (owner_id, member_id));

-- No insert policy: only request_pharmacy_access() adds rows. The owner can
-- change nothing but the status, or they could add people who never asked.
create policy "Owners can accept members"
  on public.pharmacy_members for update
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);
revoke update on public.pharmacy_members from anon, authenticated;
grant update (status) on public.pharmacy_members to authenticated;

create policy "Owners can remove members and members can leave"
  on public.pharmacy_members for delete
  using (auth.uid() in (owner_id, member_id));

-- security definer so the policies below don't re-enter the members' RLS.
create or replace function public.has_pharmacy_access(owner uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() = owner
    or exists (
      select 1 from public.pharmacy_members
      where owner_id = owner and member_id = auth.uid() and status = 'accepted'
    );
$$;

-- --- Medicines: now shared; the expiry date is the package's ---

alter table public.medications drop column expires_on;

drop policy "Users manage their own medications" on public.medications;
create policy "The house manages medications"
  on public.medications for all
  using (public.has_pharmacy_access(user_id))
  with check (public.has_pharmacy_access(user_id));

-- --- Packages, stock and doses ---

create table public.medication_packages (
  -- What the QR label holds.
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  medication_id uuid references public.medications(id) on delete cascade not null,
  -- Where it is kept ('Cozinha', 'Bolsa').
  place text,
  expires_on date,
  -- Finished or thrown away.
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- What was in the package and recounts, in pills or ml. What is left is the
-- sum of these minus the package's doses; never stored.
create table public.medication_stock_moves (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  package_id uuid references public.medication_packages(id) on delete cascade not null,
  amount numeric(12, 4) not null check (amount <> 0),
  reason text not null default 'compra' check (reason in ('compra', 'ajuste')),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.medication_doses (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  medication_id uuid references public.medications(id) on delete cascade not null,
  -- Null: didn't come out of a package at home, or was taken before the
  -- package was counted.
  package_id uuid references public.medication_packages(id) on delete set null,
  -- The account of who took it, when they have one; each person's app shows
  -- their own as 'Eu'. person is the name, for everyone else.
  taken_by uuid references public.profiles(id) on delete set null,
  person text not null check (person <> ''),
  taken_at timestamptz not null,
  -- In pills or ml, so 20 drops at 20 drops/ml is 1.
  amount numeric(12, 4) not null check (amount > 0),
  reason text,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index medication_packages_user_idx
  on public.medication_packages (user_id, medication_id);
create index medication_stock_moves_user_idx
  on public.medication_stock_moves (user_id);
create index medication_stock_moves_package_idx
  on public.medication_stock_moves (package_id);
create index medication_doses_user_idx
  on public.medication_doses (user_id, taken_at desc);
create index medication_doses_medication_idx
  on public.medication_doses (medication_id);
create index medication_doses_package_idx
  on public.medication_doses (package_id);

alter table public.medication_packages enable row level security;
alter table public.medication_stock_moves enable row level security;
alter table public.medication_doses enable row level security;

create policy "The house manages medication packages"
  on public.medication_packages for all
  using (public.has_pharmacy_access(user_id))
  with check (public.has_pharmacy_access(user_id));

create policy "The house manages medication stock"
  on public.medication_stock_moves for all
  using (public.has_pharmacy_access(user_id))
  with check (public.has_pharmacy_access(user_id));

create policy "The house manages medication doses"
  on public.medication_doses for all
  using (public.has_pharmacy_access(user_id))
  with check (public.has_pharmacy_access(user_id));

-- --- Joining ---

-- Called with a scanned label. Returns 'accepted' (already in), 'pending'
-- (asked, now or before) or 'not_found'.
create or replace function public.request_pharmacy_access(package uuid)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  pharmacy uuid;
  result text;
begin
  if me is null then
    return 'not_found';
  end if;
  select user_id into pharmacy from public.medication_packages where id = package;
  if pharmacy is null then
    return 'not_found';
  end if;
  if public.has_pharmacy_access(pharmacy) then
    return 'accepted';
  end if;
  insert into public.pharmacy_members (owner_id, member_id, owner_name, member_name)
  select pharmacy, me,
    coalesce(nullif(trim(o.display_name), ''), split_part(o.email, '@', 1), 'Dono'),
    coalesce(nullif(trim(m.display_name), ''), split_part(m.email, '@', 1), 'Alguém')
  from public.profiles o, public.profiles m
  where o.id = pharmacy and m.id = me
  on conflict (owner_id, member_id) do nothing;
  select status into result from public.pharmacy_members
  where owner_id = pharmacy and member_id = me;
  return coalesce(result, 'not_found');
end;
$$;

revoke execute on function public.request_pharmacy_access(uuid) from public, anon;
grant execute on function public.request_pharmacy_access(uuid) to authenticated;

alter publication supabase_realtime add table
  public.pharmacy_members,
  public.medication_packages,
  public.medication_stock_moves,
  public.medication_doses;
