-- Alexa quick actions (on top of 063): the Lambda (C:\dev\AlexaCompras,
-- quick.mjs) recognizes the common requests with regexes ("dormi 15
-- minutos", "me lembra de X amanhã", "gastei 20 reais com pão", "coloca
-- leite na lista", "marca que fiz yoga"...) and saves them straight away
-- through alexa_do, without the PC or the model. Anything it doesn't
-- recognize still goes to alexa_ask as before.
--
-- Both exchanges are written to the Alexa session's bot chat like a normal
-- turn (user message 'done', assistant reply with model 'regex' and the
-- same `actions` the worker writes), so they show up in the app's Chat tab
-- and can be undone there.
--
--   alexa_do(token, session, device, text, action, args)
--       -> {status: 'done', say} | {status: 'no_match' | 'invalid', ...}
--   alexa_undo(token, session) -> {status: 'undone' | 'nothing', say}
--
-- Actions and args (dates are YYYY-MM-DD and times ISO, already worked out
-- by the Lambda in São Paulo time):
--   expense  {items: [{item, valor, local?, data?}]}   -> purchases
--   shopping {items: [text]}                           -> shopping_items
--   todo     {items: [text]}                           -> todos
--   event    {title, date, start?, end?}               -> todos (event card)
--   sleep    {events: [{type: 'sleep'|'wake', at}]}    -> sleep_events
--   weight   {kg}                                      -> weight_entries
--   meter    {kind: 'energy'|'water', value}           -> utility_readings
--   habit    {words: [..], amount?, minutes?, date?}   -> habit_logs
--            (no_match when no single habit fits: the Lambda then asks the
--            model instead)
--
-- Run by hand in the SQL editor, after 063.


create or replace function public.alexa_fold(p text)
returns text
language sql
immutable
as $$
  select lower(translate(coalesce(p, ''),
    'áàâãäéèêëíìîïóòôõöúùûüçñÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑ',
    'aaaaaeeeeiiiiooooouuuucnAAAAAEEEEIIIIOOOOOUUUUCN'));
$$;

-- 25.9 -> '25 reais e 90 centavos'
create or replace function public.alexa_brl(v numeric)
returns text
language sql
immutable
as $$
  select case
    when v is null then ''
    when round(v * 100)::bigint % 100 = 0 then
      trunc(v)::bigint::text || case when trunc(v) = 1 then ' real' else ' reais' end
    when trunc(v) = 0 then (round(v * 100)::bigint % 100)::text || ' centavos'
    else trunc(v)::bigint::text || case when trunc(v) = 1 then ' real' else ' reais' end
         || ' e ' || (round(v * 100)::bigint % 100)::text || ' centavos'
  end;
$$;

-- 82.4 -> '82,4'
create or replace function public.alexa_num(v numeric)
returns text
language sql
immutable
as $$
  select replace(trim(trailing '.' from trim(trailing '0' from
           case when v = trunc(v) then trunc(v)::text || '.' else v::text end)), '.', ',');
$$;

-- {'a','b','c'} -> 'a, b e c'
create or replace function public.alexa_join(p text[])
returns text
language sql
immutable
as $$
  select case
    when coalesce(array_length(p, 1), 0) = 0 then ''
    when array_length(p, 1) = 1 then p[1]
    else array_to_string(p[1:array_length(p, 1) - 1], ', ') || ' e ' || p[array_length(p, 1)]
  end;
$$;

-- 'hoje', 'amanhã', 'na sexta', 'dia 25 de dezembro'
create or replace function public.alexa_day(d date, today date)
returns text
language sql
immutable
as $$
  select case
    when d = today then 'hoje'
    when d = today + 1 then 'amanhã'
    when d = today + 2 then 'depois de amanhã'
    when d = today - 1 then 'ontem'
    when d = today - 2 then 'anteontem'
    when d between today + 3 and today + 6 then
      (array['no domingo', 'na segunda', 'na terça', 'na quarta', 'na quinta',
             'na sexta', 'no sábado'])[extract(dow from d)::int + 1]
    else 'dia ' || extract(day from d)::int || ' de ' ||
      (array['janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto',
             'setembro', 'outubro', 'novembro', 'dezembro'])[extract(month from d)::int]
  end;
$$;

create or replace function public.alexa_user(p_token uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_user uuid;
begin
  select user_id into v_user from public.alexa_tokens where token = p_token;
  if v_user is null then
    raise exception 'invalid alexa token' using errcode = '28000';
  end if;
  return v_user;
end;
$$;

-- The Alexa session's bot chat (same as alexa_ask in 063).
create or replace function public.alexa_chat(p_user uuid, p_session text, p_device text)
returns uuid
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_chat uuid;
begin
  select id into v_chat from public.bot_chats
   where user_id = p_user and kind = 'alexa' and alexa_session = p_session
   limit 1;
  if v_chat is null then
    insert into public.bot_chats (user_id, kind, alexa_session, alexa_device)
    values (p_user, 'alexa', p_session, p_device)
    returning id into v_chat;
  end if;
  return v_chat;
end;
$$;

-- Owner of the Gastos/Compras list the user keeps (worker.target_list): a
-- shared list they accepted wins; with several, the one used last.
create or replace function public.alexa_list_owner(p_user uuid)
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (select i.inviter_id
       from public.list_invites i
       left join lateral (select max(p.created_at) as last_at from public.purchases p
                           where p.user_id = i.inviter_id) l on true
      where i.invitee_id = p_user and i.status = 'accepted'
      order by l.last_at desc nulls last
      limit 1),
    p_user);
$$;


create or replace function public.alexa_do(
  p_token uuid,
  p_session text,
  p_device text,
  p_text text,
  p_action text,
  p_args jsonb
)
returns json
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_user uuid := public.alexa_user(p_token);
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_owner uuid;
  v_rows jsonb := '[]';
  v_tool text;
  v_say text;
  v_summary text;
  v_id uuid;
  v_item jsonb;
  v_text text;
  v_names text[] := '{}';
  v_dupes text[] := '{}';
  v_sum numeric := 0;
  v_total numeric;
  v_day date;
  v_cat uuid;
  v_title text;
  v_start text;
  v_at timestamptz;
  v_sleep timestamptz;
  v_wake timestamptz;
  v_mins int;
  v_prev numeric;
  v_val numeric;
  v_kind text;
  v_habit public.habits;
  v_best public.habits;
  v_best_score int := 0;
  v_tie boolean := false;
  v_score int;
  v_word text;
  v_words text[];
  v_goal numeric;
  v_done numeric;
  v_from date;
  v_to date;
  v_unit text;
  v_chat uuid;
  v_now timestamptz;
begin
  if coalesce(btrim(p_text), '') = '' then
    raise exception 'empty text' using errcode = '22023';
  end if;
  p_args := coalesce(p_args, '{}');

  if p_action = 'expense' then
    v_tool := 'add_expenses';
    v_owner := public.alexa_list_owner(v_user);
    for v_item in select * from jsonb_array_elements(coalesce(p_args->'items', '[]')) loop
      v_text := btrim(v_item->>'item');
      v_val := round((v_item->>'valor')::numeric, 2);
      continue when coalesce(v_text, '') = '' or coalesce(v_val, 0) <= 0;
      v_day := least(coalesce(nullif(v_item->>'data', '')::date, v_today), v_today);
      -- The category this item got last time.
      select category_id into v_cat from public.purchases
       where user_id = v_owner and public.alexa_fold(item) = public.alexa_fold(v_text)
         and category_id is not null
       order by created_at desc limit 1;
      insert into public.purchases (user_id, purchase_date, item, valor, local, category_id)
      values (v_owner, v_day, v_text, v_val, nullif(btrim(v_item->>'local'), ''), v_cat)
      returning id into v_id;
      v_rows := v_rows || jsonb_build_object('table', 'purchases', 'id', v_id);
      v_names := v_names || (v_text || ', ' || public.alexa_brl(v_val)
                             || case when v_day <> v_today
                                     then ' ' || public.alexa_day(v_day, v_today) else '' end);
      v_sum := v_sum + v_val;
    end loop;
    if cardinality(v_names) = 0 then
      return json_build_object('status', 'invalid');
    end if;
    select coalesce(sum(valor), 0) into v_total from public.purchases
     where user_id = v_owner and purchase_date = v_today;
    v_say := 'Anotei ' || public.alexa_join(v_names) || '. Hoje já são '
             || public.alexa_brl(v_total) || '.';
    v_summary := case when cardinality(v_names) = 1
                      then 'Gasto: ' || (p_args->'items'->0->>'item') || ' R$ '
                           || replace(to_char(v_sum, 'FM999999990.00'), '.', ',')
                      else cardinality(v_names) || ' gastos, R$ '
                           || replace(to_char(v_sum, 'FM999999990.00'), '.', ',') end;

  elsif p_action = 'shopping' then
    v_tool := 'add_shopping_items';
    v_owner := public.alexa_list_owner(v_user);
    for v_text in select btrim(x) from jsonb_array_elements_text(coalesce(p_args->'items', '[]')) x loop
      continue when coalesce(v_text, '') = '';
      if exists (select 1 from public.shopping_items
                  where user_id = v_owner and not is_purchased
                    and public.alexa_fold(item) = public.alexa_fold(v_text)) then
        v_dupes := v_dupes || v_text;
        continue;
      end if;
      insert into public.shopping_items (user_id, item) values (v_owner, v_text)
      returning id into v_id;
      v_rows := v_rows || jsonb_build_object('table', 'shopping_items', 'id', v_id);
      v_names := v_names || v_text;
    end loop;
    if cardinality(v_names) = 0 and cardinality(v_dupes) = 0 then
      return json_build_object('status', 'invalid');
    end if;
    v_say := case when cardinality(v_names) > 0
                  then 'Coloquei na lista: ' || public.alexa_join(v_names) || '.' else '' end
          || case when cardinality(v_dupes) = 1
                  then ' ' || v_dupes[1] || ' já estava na lista.'
                  when cardinality(v_dupes) > 1
                  then ' ' || public.alexa_join(v_dupes) || ' já estavam na lista.' else '' end;
    v_summary := 'Compras: ' || public.alexa_join(v_names);

  elsif p_action = 'todo' then
    v_tool := 'add_todos';
    for v_text in select btrim(x) from jsonb_array_elements_text(coalesce(p_args->'items', '[]')) x loop
      continue when coalesce(v_text, '') = '';
      insert into public.todos (user_id, title) values (v_user, v_text) returning id into v_id;
      v_rows := v_rows || jsonb_build_object('table', 'todos', 'id', v_id);
      v_names := v_names || v_text;
    end loop;
    if cardinality(v_names) = 0 then
      return json_build_object('status', 'invalid');
    end if;
    v_say := 'Anotei nos afazeres: ' || public.alexa_join(v_names) || '.';
    v_summary := case when cardinality(v_names) = 1 then 'Afazer: ' else 'Afazeres: ' end
                 || public.alexa_join(v_names);

  elsif p_action = 'event' then
    v_tool := 'create_event';
    v_title := btrim(replace(p_args->>'title', E'\n', ' '));
    v_day := nullif(p_args->>'date', '')::date;
    v_start := nullif(p_args->>'start', '');
    if coalesce(v_title, '') = '' or v_day is null or v_day < v_today then
      return json_build_object('status', 'invalid');
    end if;
    -- Event card text, as agent.event_title / lib/models/todo_card.dart.
    insert into public.todos (user_id, title)
    values (v_user, '---' || E'\n' || concat_ws(E'\n',
              'type: event', 'title: ' || v_title, 'date: ' || v_day::text,
              'start: ' || v_start, 'end: ' || nullif(p_args->>'end', ''))
            || E'\n---\n')
    returning id into v_id;
    v_rows := v_rows || jsonb_build_object('table', 'todos', 'id', v_id);
    v_say := 'Lembrete criado: ' || v_title || ', ' || public.alexa_day(v_day, v_today)
             || coalesce(' às ' || v_start, '') || '.';
    v_summary := 'Evento: ' || v_title || ' (' || to_char(v_day, 'DD/MM')
                 || coalesce(' ' || v_start, '') || ')';

  elsif p_action = 'sleep' then
    v_tool := 'log_sleep';
    for v_item in select * from jsonb_array_elements(coalesce(p_args->'events', '[]')) loop
      continue when coalesce(v_item->>'type', '') not in ('sleep', 'wake');
      v_at := (v_item->>'at')::timestamptz;
      continue when v_at is null or v_at > now() + interval '3 hours';
      insert into public.sleep_events (user_id, event_type, occurred_at)
      values (v_user, v_item->>'type', v_at) returning id into v_id;
      v_rows := v_rows || jsonb_build_object('table', 'sleep_events', 'id', v_id);
      if v_item->>'type' = 'sleep' then v_sleep := v_at; else v_wake := v_at; end if;
    end loop;
    if v_sleep is null and v_wake is null then
      return json_build_object('status', 'invalid');
    end if;
    if v_sleep is not null and v_wake is not null then
      v_mins := (extract(epoch from v_wake - v_sleep) / 60)::int;
      v_say := 'Anotei ' || case
                 when v_mins < 60 then v_mins || ' minutos'
                 when v_mins % 60 = 0 then (v_mins / 60) || case when v_mins / 60 = 1 then ' hora' else ' horas' end
                 else (v_mins / 60) || case when v_mins / 60 = 1 then ' hora' else ' horas' end
                      || ' e ' || (v_mins % 60) || ' minutos' end
               || ' de sono, das ' || to_char(v_sleep at time zone 'America/Sao_Paulo', 'HH24:MI')
               || ' às ' || to_char(v_wake at time zone 'America/Sao_Paulo', 'HH24:MI') || '.';
      v_summary := 'Sono: ' || to_char(v_sleep at time zone 'America/Sao_Paulo', 'HH24:MI') || '–'
                   || to_char(v_wake at time zone 'America/Sao_Paulo', 'HH24:MI')
                   || ' (' || (v_mins / 60) || 'h' || lpad((v_mins % 60)::text, 2, '0') || ')';
    elsif v_sleep is not null then
      v_say := case when v_sleep > now() - interval '10 minutes' then 'Boa noite! Anotei que você foi dormir.'
                    else 'Anotei que você dormiu às '
                         || to_char(v_sleep at time zone 'America/Sao_Paulo', 'HH24:MI') || '.' end;
      v_summary := 'Sono: dormiu às ' || to_char(v_sleep at time zone 'America/Sao_Paulo', 'HH24:MI');
    else
      v_say := case when v_wake > now() - interval '10 minutes' then 'Bom dia! Anotei que você acordou.'
                    else 'Anotei que você acordou às '
                         || to_char(v_wake at time zone 'America/Sao_Paulo', 'HH24:MI') || '.' end;
      v_summary := 'Sono: acordou às ' || to_char(v_wake at time zone 'America/Sao_Paulo', 'HH24:MI');
    end if;

  elsif p_action = 'weight' then
    v_tool := 'log_weight';
    v_val := round((p_args->>'kg')::numeric, 2);
    if v_val is null or v_val < 20 or v_val > 400 then
      return json_build_object('status', 'invalid');
    end if;
    select weight_kg into v_prev from public.weight_entries
     where user_id = v_user order by recorded_at desc limit 1;
    insert into public.weight_entries (user_id, weight_kg, recorded_at)
    values (v_user, v_val, now()) returning id into v_id;
    v_rows := v_rows || jsonb_build_object('table', 'weight_entries', 'id', v_id);
    v_say := 'Anotei ' || public.alexa_num(v_val) || ' quilos'
             || case when v_prev is null or v_prev = v_val then '.'
                     when v_val < v_prev then ', ' || public.alexa_num(v_prev - v_val) || ' a menos que da última vez.'
                     else ', ' || public.alexa_num(v_val - v_prev) || ' a mais que da última vez.' end;
    v_summary := 'Peso: ' || public.alexa_num(v_val) || ' kg';

  elsif p_action = 'meter' then
    v_tool := 'log_meter';
    v_kind := p_args->>'kind';
    v_val := (p_args->>'value')::numeric;
    if v_kind not in ('energy', 'water') or coalesce(v_val, -1) < 0 then
      return json_build_object('status', 'invalid');
    end if;
    insert into public.utility_readings (user_id, kind, value, recorded_at)
    values (v_user, v_kind, v_val, now()) returning id into v_id;
    v_rows := v_rows || jsonb_build_object('table', 'utility_readings', 'id', v_id);
    v_say := 'Anotei a leitura da ' || case when v_kind = 'energy' then 'luz' else 'água' end
             || ': ' || public.alexa_num(v_val) || '.';
    v_summary := case when v_kind = 'energy' then 'Luz' else 'Água' end
                 || ': leitura ' || public.alexa_num(v_val);

  elsif p_action = 'habit' then
    v_tool := 'log_habit';
    v_words := array(select public.alexa_fold(x)
                       from jsonb_array_elements_text(coalesce(p_args->'words', '[]')) x);
    -- Score each habit by how many words of its name the user said (or a
    -- word starting the same way: "meditei" ~ "Meditação").
    for v_habit in select * from public.habits
                    where user_id = v_user and not is_archived order by sort_order loop
      v_score := 0;
      foreach v_word in array regexp_split_to_array(public.alexa_fold(v_habit.name), '[^a-z0-9]+') loop
        continue when length(v_word) < 3
          or v_word in ('de', 'da', 'do', 'das', 'dos', 'para', 'pra', 'com', 'sem', 'por',
                        'uma', 'um', 'meu', 'minha', 'dia', 'vezes', 'min', 'minutos');
        if exists (select 1 from unnest(v_words) k
                    where k = v_word
                       or (length(k) >= 4 and length(v_word) >= 4 and left(k, 4) = left(v_word, 4))) then
          v_score := v_score + 1;
        end if;
      end loop;
      if v_score > v_best_score then
        v_best := v_habit; v_best_score := v_score; v_tie := false;
      elsif v_score > 0 and v_score = v_best_score then
        v_tie := true;
      end if;
    end loop;
    if v_best_score = 0 or v_tie then
      return json_build_object('status', 'no_match');
    end if;

    v_day := least(coalesce(nullif(p_args->>'date', '')::date, v_today), v_today);
    v_goal := coalesce(v_best.goal_target, 1);
    v_unit := case when v_best.goal_type = 'duration' then 'minutos'
                   else coalesce(v_best.goal_unit, 'vezes') end;
    if v_best.period = 'weekly' then
      v_from := v_day - (extract(isodow from v_day)::int - 1);
      v_to := v_from + 7;
    elsif v_best.period = 'monthly' then
      v_from := date_trunc('month', v_day)::date;
      v_to := (v_from + interval '1 month')::date;
    else
      v_from := v_day;
      v_to := v_day + 1;
    end if;
    select coalesce(sum(value), 0) into v_done from public.habit_logs
     where habit_id = v_best.id and log_date >= v_from and log_date < v_to;
    v_val := case
      when v_best.goal_type = 'duration' and (p_args->>'minutes') is not null
        then (p_args->>'minutes')::numeric
      when (p_args->>'amount') is not null then (p_args->>'amount')::numeric
      else v_goal - v_done end;
    v_val := round(v_val, 2);
    if v_val <= 0 then
      v_say := v_best.name || ' já estava completo.';
      v_summary := null;
    else
      insert into public.habit_logs (user_id, habit_id, log_date, value)
      values (v_user, v_best.id, v_day, v_val) returning id into v_id;
      v_rows := v_rows || jsonb_build_object('table', 'habit_logs', 'id', v_id);
      v_say := 'Marquei ' || v_best.name
               || case when v_day <> v_today then ' ' || public.alexa_day(v_day, v_today) else '' end
               || case when v_done + v_val >= v_goal then ', meta completa.'
                       else ': ' || public.alexa_num(v_done + v_val) || ' de '
                            || public.alexa_num(v_goal) || ' ' || v_unit || '.' end;
      v_summary := 'Hábito: ' || v_best.name || ' +' || public.alexa_num(v_val) || ' '
                   || case when v_best.goal_type = 'duration' then 'min' else coalesce(v_best.goal_unit, 'vezes') end
                   || case when v_done + v_val >= v_goal then ' ✓'
                           else ' (' || public.alexa_num(v_done + v_val) || '/' || public.alexa_num(v_goal) || ')' end
                   || case when v_day <> v_today then ' em ' || to_char(v_day, 'DD/MM') else '' end;
    end if;
    p_args := p_args || jsonb_build_object('habit', v_best.name, 'value', v_val, 'date', v_day);

  else
    return json_build_object('status', 'unknown_action');
  end if;

  -- Log the turn in the session's chat (shows in the app; undo works there).
  v_chat := public.alexa_chat(v_user, p_session, p_device);
  v_now := clock_timestamp();
  insert into public.bot_messages (chat_id, user_id, role, content, status, created_at, updated_at)
  values (v_chat, v_user, 'user', left(btrim(p_text), 2000), 'done', v_now, v_now);
  insert into public.bot_messages (chat_id, user_id, role, content, model, actions, created_at, updated_at)
  values (v_chat, v_user, 'assistant', btrim(v_say), 'regex',
          case when jsonb_array_length(v_rows) > 0 then jsonb_build_array(jsonb_build_object(
            'id', substr(md5(random()::text), 1, 12), 'tool', v_tool, 'args', p_args,
            'summary', v_summary, 'status', 'done', 'rows', v_rows)) end,
          v_now + interval '1 millisecond', v_now + interval '1 millisecond');
  update public.bot_chats
     set alexa_spoken_at = greatest(coalesce(alexa_spoken_at, v_now), v_now + interval '1 millisecond')
   where id = v_chat;

  return json_build_object('status', 'done', 'say', btrim(v_say));
end;
$$;


-- "Desfaz": takes back the newest thing saved in this Alexa session (quick
-- action or the model's), like the undo button in the app.
create or replace function public.alexa_undo(p_token uuid, p_session text)
returns json
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_user uuid := public.alexa_user(p_token);
  v_owners uuid[];
  v_msg public.bot_messages;
  v_action jsonb;
  v_idx int;
  v_row jsonb;
begin
  -- Rows may live in a shared list the user keeps, never anyone else's.
  v_owners := array[v_user, public.alexa_list_owner(v_user)];

  for v_msg in
    select m.* from public.bot_messages m
      join public.bot_chats c on c.id = m.chat_id
     where c.user_id = v_user and c.kind = 'alexa' and c.alexa_session = p_session
       and m.role = 'assistant' and m.actions is not null
     order by m.created_at desc
  loop
    for v_action, v_idx in
      select a, (i - 1)::int from jsonb_array_elements(v_msg.actions) with ordinality as t(a, i)
       order by i desc
    loop
      continue when v_action->>'status' is distinct from 'done'
        or jsonb_array_length(coalesce(v_action->'rows', '[]')) = 0
        -- Edits (complete, pin, move...) are put back from the app only.
        or exists (select 1 from jsonb_array_elements(v_action->'rows') r where r ? 'restore');
      for v_row in select * from jsonb_array_elements(v_action->'rows') loop
        continue when v_row->>'table' not in ('purchases', 'shopping_items', 'todos',
          'sleep_events', 'weight_entries', 'utility_readings', 'habit_logs', 'pantry_items');
        execute format('delete from public.%I where id = $1 and user_id = any($2)', v_row->>'table')
          using (v_row->>'id')::uuid, v_owners;
      end loop;
      update public.bot_messages
         set actions = jsonb_set(actions, array[v_idx::text, 'status'], '"undone"')
       where id = v_msg.id;
      return json_build_object('status', 'undone',
        'say', 'Desfeito: ' || coalesce(v_action->>'summary', 'o último registro') || '.');
    end loop;
  end loop;
  return json_build_object('status', 'nothing', 'say', 'Não achei nada para desfazer nesta conversa.');
end;
$$;


-- Supabase grants new functions to anon/authenticated by default: the
-- helpers take a user id, so only alexa_do/alexa_undo (token-checked) stay open.
revoke all on function public.alexa_user(uuid) from public, anon, authenticated;
revoke all on function public.alexa_chat(uuid, text, text) from public, anon, authenticated;
revoke all on function public.alexa_list_owner(uuid) from public, anon, authenticated;
revoke all on function public.alexa_do(uuid, text, text, text, text, jsonb) from public;
revoke all on function public.alexa_undo(uuid, text) from public;
grant execute on function public.alexa_do(uuid, text, text, text, text, jsonb) to anon, authenticated;
grant execute on function public.alexa_undo(uuid, text) to anon, authenticated;
