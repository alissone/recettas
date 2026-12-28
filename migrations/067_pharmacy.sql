-- "Farmácia" (Eu -> Farmácia): the medicines at home and how much is left,
-- who took what and when, and symptoms, illnesses and side effects. The
-- assistant chat reads and writes it too (transcriber/bot_health.py).
--
-- Private to the account, unlike Gastos/Compras: this is health data, so an
-- accepted list invite (013) does NOT give access. The other people in the
-- house are plain names in `person` ('Eu' = the account's owner).
--
-- Ids and timestamps come from the app, which works offline and upserts
-- later. archived_at = removed in the app.

create table public.medications (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  name text not null check (name <> ''),
  active_ingredient text,
  -- As printed on the box: '500 mg', '500 mg/ml'.
  strength text,
  form text not null default 'comprimido'
    check (form in ('comprimido', 'capsula', 'liquido', 'gotas', 'outro')),
  -- form 'gotas' only: stock is in ml, doses are counted in drops.
  drops_per_ml numeric(6, 2) not null default 20 check (drops_per_ml > 0),
  -- The usual dose, in pills, ml or drops.
  default_dose numeric(10, 2) check (default_dose > 0),
  -- Shortest time between two doses; the app and the assistant warn.
  min_interval_hours numeric(6, 2) check (min_interval_hours > 0),
  -- Warn when the stock gets to this.
  low_stock numeric(10, 2) check (low_stock >= 0),
  expires_on date,
  -- The manufacturer's leaflet (bula), as text, for the assistant.
  leaflet text,
  notes text,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- What came in or was corrected, in the stock unit (pills, or ml for
-- 'liquido' and 'gotas'). The stock is never stored: it is the sum of these
-- minus the doses with from_stock.
create table public.medication_stock_moves (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  medication_id uuid references public.medications(id) on delete cascade not null,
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
  person text not null default 'Eu' check (person <> ''),
  taken_at timestamptz not null,
  -- In the stock unit, so 20 drops at 20 drops/ml is 1.
  amount numeric(12, 4) not null check (amount > 0),
  -- False: didn't come out of the box at home, or was taken before the
  -- stock was counted.
  from_stock boolean not null default true,
  -- What it was for ('dor de cabeça').
  reason text,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.health_events (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references public.profiles(id) on delete cascade not null
    default auth.uid(),
  person text not null default 'Eu' check (person <> ''),
  kind text not null default 'sintoma'
    check (kind in ('sintoma', 'doenca', 'efeito')),
  title text not null check (title <> ''),
  -- 1 leve, 2 média, 3 forte.
  severity smallint check (severity between 1 and 3),
  started_at timestamptz not null,
  -- Null: still going on.
  ended_at timestamptz,
  -- kind 'efeito': the medicine suspected of causing it.
  medication_id uuid references public.medications(id) on delete set null,
  notes text,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index medications_user_idx on public.medications (user_id);
create index medication_stock_moves_user_idx
  on public.medication_stock_moves (user_id, medication_id);
create index medication_doses_user_idx
  on public.medication_doses (user_id, taken_at desc);
create index medication_doses_medication_idx
  on public.medication_doses (medication_id);
create index health_events_user_idx
  on public.health_events (user_id, started_at desc);

alter table public.medications enable row level security;
alter table public.medication_stock_moves enable row level security;
alter table public.medication_doses enable row level security;
alter table public.health_events enable row level security;

create policy "Users manage their own medications"
  on public.medications for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

create policy "Users manage their own medication stock"
  on public.medication_stock_moves for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

create policy "Users manage their own medication doses"
  on public.medication_doses for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

create policy "Users manage their own health events"
  on public.health_events for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

alter publication supabase_realtime add table
  public.medications,
  public.medication_stock_moves,
  public.medication_doses,
  public.health_events;
