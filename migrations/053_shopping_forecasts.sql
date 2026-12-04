-- Previsão de compras (Compras > Previsão): o app pede um relatório
-- inserindo uma linha com status = 'requested'; o worker do PC
-- (transcriber/worker.py -> scripts/previsao_compras.py) lê os gastos dos
-- últimos 60 dias, agrupa variações com o modelo local (Qwen4), estima
-- quanto dura cada produto, cruza com a lista de compras atual e grava o
-- resultado em `report`. Mesmo fluxo de job_replies: requested ->
-- processing -> done | error. O app mostra o último relatório pronto.
create table public.shopping_forecasts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade not null,
  status text not null default 'requested'
    check (status in ('requested', 'processing', 'done', 'error')),
  -- Janela de gastos analisada.
  days int not null default 60,
  -- Filled by the worker: see build_report() in scripts/previsao_compras.py.
  report jsonb,
  model text,
  error_message text,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create index shopping_forecasts_user_created_idx
  on public.shopping_forecasts (user_id, created_at desc);

alter table public.shopping_forecasts enable row level security;

create policy "Users can view their own shopping forecasts"
  on public.shopping_forecasts for select
  using (auth.uid() = user_id);

create policy "Users can create their own shopping forecasts"
  on public.shopping_forecasts for insert
  with check (auth.uid() = user_id);

create policy "Users can update their own shopping forecasts"
  on public.shopping_forecasts for update
  using (auth.uid() = user_id);

create policy "Users can delete their own shopping forecasts"
  on public.shopping_forecasts for delete
  using (auth.uid() = user_id);

-- The worker wakes on inserts/updates; the app watches its rows live.
alter publication supabase_realtime add table public.shopping_forecasts;
