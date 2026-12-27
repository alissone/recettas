import json, sys
sys.path.insert(0, r"C:/Users/Alisson/Documents/Projetos/recettas/scripts")
from previsao_compras import read_env, sb_get, DEFAULT_URL

env = read_env()
url = env.get("SUPABASE_URL") or DEFAULT_URL
key = env["SUPABASE_SERVICE_ROLE_KEY"]
cats = {c["id"]: c["name"] for c in sb_get(url, key, "purchase_categories", {"select": "id,name"})}
rows = sb_get(url, key, "purchases", {"select": "purchase_date,item,valor,category_id,user_id",
                                      "purchase_date": "gte.2025-06-01", "order": "purchase_date.asc"})
for r in rows:
    r["cat"] = cats.get(r.pop("category_id"), "")
out = r"C:/Users/Alisson/Documents/Projetos/recettas/.tmp_analise/purchases.json"
json.dump(rows, open(out, "w", encoding="utf-8"), ensure_ascii=False)
print(len(rows), sorted(set(cats.values())))
