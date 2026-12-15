-- Média diária de nutrientes por usuário, em todo o histórico (Hábitos >
-- Nutrição). Rode no SQL editor do Supabase; só lê.
--
-- Como conta:
--   - Cada registro em food_entries é um alimento (food_id) ou uma receita
--     (recipe_id). Alimento: valor do nutriente por base_amount do alimento
--     x quantidade comida. Receita: soma dos ingredientes, proporcional aos
--     gramas comidos do prato pronto (peso = yield_amount, ou a soma dos
--     ingredientes), igual ao app (lib/models/recipe.dart).
--   - A média é o total do usuário dividido pelos dias em que ele registrou
--     alguma coisa (dias sem registro não entram; um dia com registro em que
--     um nutriente não aparece conta como 0 desse nutriente).
--   - Um alimento sem o valor de um nutriente simplesmente não soma nele,
--     como no app: as médias são tão completas quanto o catálogo.
--
-- Primeira consulta: um resumo por usuário com os principais nutrientes.
-- Segunda (mais abaixo): todos os nutrientes, uma linha por usuário e
-- nutriente, com nome e unidade.

with entry_nutrients as (
  -- Um alimento.
  select e.user_id, e.entry_date, fn.nutrient_id,
         fn.amount * e.amount / f.base_amount as amount
    from public.food_entries e
    join public.foods f on f.id = e.food_id
    join public.food_nutrients fn on fn.food_id = f.id
  union all
  -- Uma receita: os ingredientes, na proporção do prato que foi comida.
  select e.user_id, e.entry_date, fn.nutrient_id,
         fn.amount * ri.amount / f.base_amount * e.amount / w.weight
    from public.food_entries e
    join public.recipes r on r.id = e.recipe_id
    join lateral (
      select coalesce(nullif(r.yield_amount, 0), sum(ri2.amount)) as weight
        from public.recipe_ingredients ri2
       where ri2.recipe_id = r.id
    ) w on w.weight > 0
    join public.recipe_ingredients ri on ri.recipe_id = r.id
    join public.foods f on f.id = ri.food_id
    join public.food_nutrients fn on fn.food_id = f.id
),
days as (
  select user_id,
         count(distinct entry_date) as days,
         min(entry_date) as first_day,
         max(entry_date) as last_day
    from public.food_entries
   group by user_id
),
per_day as (
  select n.user_id, n.nutrient_id, sum(n.amount) / d.days as amount
    from entry_nutrients n
    join days d using (user_id)
   group by n.user_id, n.nutrient_id, d.days
)
select coalesce(p.display_name, p.email, d.user_id::text) as usuario,
       d.days      as dias_registrados,
       d.first_day as primeiro_dia,
       d.last_day  as ultimo_dia,
       round(max(a.amount) filter (where a.nutrient_id = 'calories'), 0)      as "calorias (kcal)",
       round(max(a.amount) filter (where a.nutrient_id = 'protein'), 1)       as "proteína (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'carbohydrates'), 1) as "carboidratos (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'sugar'), 1)         as "açúcares (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'addedSugar'), 1)    as "açúcar adicionado (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'fiber'), 1)         as "fibra (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'fat'), 1)           as "gorduras (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'saturatedFat'), 1)  as "gordura saturada (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'transFat'), 2)      as "gordura trans (g)",
       round(max(a.amount) filter (where a.nutrient_id = 'cholesterol'), 0)   as "colesterol (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'sodium'), 0)        as "sódio (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminA'), 0)      as "vitamina A (µg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB1'), 2)     as "vitamina B1 (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB2'), 2)     as "vitamina B2 (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB3'), 1)     as "vitamina B3 (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB5'), 2)     as "vitamina B5 (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB6'), 2)     as "vitamina B6 (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB7'), 1)     as "vitamina B7 (µg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB9'), 0)     as "vitamina B9 (µg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminB12'), 2)    as "vitamina B12 (µg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminC'), 1)      as "vitamina C (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminD'), 2)      as "vitamina D (µg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminE'), 2)      as "vitamina E (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'vitaminK'), 1)      as "vitamina K (µg)",
       round(max(a.amount) filter (where a.nutrient_id = 'calcium'), 0)       as "cálcio (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'iron'), 1)          as "ferro (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'magnesium'), 0)     as "magnésio (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'potassium'), 0)     as "potássio (mg)",
       round(max(a.amount) filter (where a.nutrient_id = 'zinc'), 1)          as "zinco (mg)"
  from days d
  left join per_day a using (user_id)
  left join public.profiles p on p.id = d.user_id
 group by d.user_id, p.display_name, p.email, d.days, d.first_day, d.last_day
 order by usuario;


-- Todos os nutrientes, uma linha por usuário e nutriente.
with entry_nutrients as (
  select e.user_id, e.entry_date, fn.nutrient_id,
         fn.amount * e.amount / f.base_amount as amount
    from public.food_entries e
    join public.foods f on f.id = e.food_id
    join public.food_nutrients fn on fn.food_id = f.id
  union all
  select e.user_id, e.entry_date, fn.nutrient_id,
         fn.amount * ri.amount / f.base_amount * e.amount / w.weight
    from public.food_entries e
    join public.recipes r on r.id = e.recipe_id
    join lateral (
      select coalesce(nullif(r.yield_amount, 0), sum(ri2.amount)) as weight
        from public.recipe_ingredients ri2
       where ri2.recipe_id = r.id
    ) w on w.weight > 0
    join public.recipe_ingredients ri on ri.recipe_id = r.id
    join public.foods f on f.id = ri.food_id
    join public.food_nutrients fn on fn.food_id = f.id
),
days as (
  select user_id, count(distinct entry_date) as days
    from public.food_entries
   group by user_id
)
select coalesce(p.display_name, p.email, n.user_id::text) as usuario,
       d.days as dias_registrados,
       nu.category as categoria,
       nu.name as nutriente,
       round(sum(n.amount) / d.days, 3) as media_por_dia,
       nu.unit as unidade
  from entry_nutrients n
  join days d using (user_id)
  join public.nutrients nu on nu.id = n.nutrient_id
  left join public.profiles p on p.id = n.user_id
 group by n.user_id, p.display_name, p.email, d.days, nu.id, nu.category, nu.name,
          nu.unit, nu.sort_order
 order by usuario, nu.sort_order;
