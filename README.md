# Recettas

A household app for the family: shared to-dos, purchase/expense tracking (with
receipt photo scanning), and recipes. Built with Flutter and Supabase, targeting
Android, iOS, Windows, macOS and Linux from a single codebase.

## Features

- **Afazeres (To-dos)** — offline-first task list. Drag to reorder, swipe left
  to delete, swipe right to assign a color-coded category. Works fully offline
  and syncs in the background once connectivity returns.
- **Compras (Purchases)** — track expenses by date, item, value, place and
  category. Add entries manually, or snap/upload a receipt photo to have it
  queued for OCR extraction — also from the assistant chat, which takes
  photos (camera/gallery, read by a vision model on the PC) and can save a
  receipt's items through the same queue (migration 059).
- **Chat notifications** — no APNs/FCM: a new chat message or assistant reply
  is copied to the recipient's Discord webhook by a Postgres trigger (pg_net,
  migration 061; rows in `public.discord_notify`, one webhook per user, seeded
  from a git-ignored `scripts/discord_targets.local.sql`). Its link,
  `https://recettas-chat.web.app/abrir.html?chat=<id>`, opens the app through
  the `recettas://` scheme, or else the web build (`web/abrir.html`,
  `DeepLinkService`).
- **Receitas (Recipes)** — browse recipes (public, read-only).
- **Hábitos (Habits)** — three trackers behind one summary tab:
  - *Nutrição*: log how much of a food you ate and see the day's nutrient
    intake charted against a named recommendation set. The nutrient and food
    catalogs are seeded by hand in SQL; the app only reads them.
  - *Academia*: per day, which exercises you did — sets, reps and one weight
    each (no drop sets). The exercise catalog, photos included, is seeded by
    hand too.
  - *Hábitos*: custom habits with an icon, color, image and a counter- or
    duration-based goal over a daily/weekly/monthly period, each with a month
    calendar heatmap of how much you did per day.
- **Perfil (Profile)** — Supabase email/password auth and profile info.

## Architecture

- **Flutter** app, single codebase for mobile and desktop.
- **Supabase** (Postgres + Auth + Storage) is the backend. There is no
  CLI-managed migration flow — SQL files under [`migrations/`](migrations) are
  applied by hand, in numeric order, via the Supabase SQL editor. All
  user-owned tables have row-level security scoped to `auth.uid()`; `recipes`,
  `nutrients`, `foods` and `exercises` are public read-only catalogs.
- **Storage buckets**: `receipts` (private, per-user folders) for receipt
  photos, and `habits` (private, readable by any signed-in account) for habit,
  food and exercise pictures. Habit images are uploaded from the app; food and
  exercise images are uploaded through the Supabase dashboard and their
  `image_path` set by hand alongside the catalog rows. Because the bucket is
  private, images are fetched through short-lived signed URLs memoized by
  `SupabaseService.habitImageUrl`.
- **Offline-first sync** (todos only): `lib/services/local_db.dart` keeps a
  SQLite cache (via `sqflite`, or `sqflite_common_ffi` on Windows/Linux), and
  `lib/services/todo_repository.dart` reads/writes that cache first so the UI
  is instant and usable offline. Writes are queued in a local `pending_ops`
  table and pushed to Supabase in the background with retry; a small sync
  indicator in the UI reflects `synced` / `syncing` / `offline` state.
- **Sharing files into the app (iOS)**: there is deliberately **no share
  extension**. An extension can only hand bytes to the app through an App
  Group, and App Groups need a paid Apple Developer membership — a free
  personal team can't enable the capability (nor Keychain Sharing, the
  usual way to get the Supabase session across). Instead `Runner`
  declares `CFBundleDocumentTypes` for `public.data` with
  `LSSupportsOpeningDocumentsInPlace = false`, which puts Recettas in the
  share sheet's app row for any file. iOS copies the file into
  `Documents/Inbox/` and launches the app;
  `ios/Runner/SceneDelegate.swift` (a `FlutterSceneDelegate` subclass —
  with a scene manifest, URLs go to the scene, not to `AppDelegate`)
  hands the URL to `ios/Runner/IncomingFiles.swift`, which also sweeps
  the Inbox so a missed callback still gets the file through.
  `lib/services/incoming_files_service.dart` *pulls* that queue at
  startup and on every resume rather than being pushed to, so a file that
  arrives before the engine is up isn't dropped, and holds anything that
  lands while signed out until the session is back. It then uploads into
  Arquivos. The tradeoff: this catches files and images, but **not**
  shared plain text or URLs — those really do need an extension.
- **"Tarefas" widget (iOS 17+)**: `ios/TodoWidget` is a WidgetKit
  extension for the Home Screen (small/medium/large) and Lock Screen
  (rectangular/inline/circular) showing the first open todos, "@today"
  pins on top; "@daily" events only if "Mostrar eventos" is on. For the
  same App Group reason it can't read the app's cache or session, so it
  calls the `widget_todos` RPC itself (migration 060) with a per-account
  code from Afazeres > ⋮ > Widget, pasted once into the widget's settings
  (hold > Editar widget). The app asks it to refetch after every sync
  (`lib/services/widget_service.dart` -> `ios/Runner/WidgetReloader.swift`);
  otherwise it refreshes every ~15 minutes and at midnight.
- **Receipt OCR pipeline**: a receipt photo is uploaded to the private
  `receipts` storage bucket and a row is inserted into `receipt_jobs`
  (`queued`). From the Receipt Queue screen, processing is triggered
  **manually**: "Processar" sets the job to `requested` and the PC worker
  (`transcriber/worker.py`, `receipt_task`) reads the photo with the local
  Qwen4 35B-A3B vision model (`RECEIPT_MODEL`, prompt in
  `transcriber/receipt_prompt.md`), and writes `purchases` rows linked back
  to the job (migration 058). Processing is manual rather than automatic
  because the PC isn't always on; a job waits until it is.
- **Standard purchase names**: `assets/purchase_names.json` is the list of
  products (~180) with regex patterns. Compras > ⋮ > Padronizar nomes renames
  the month's purchases to it ("Leite em Po CCGL" -> "Leite em pó",
  "2 pães Carol" -> "Pão x2 (Carol)"), the worker applies it to receipt
  items, and `scripts/padronizar_gastos.py [--aplicar]` cleans older months.
  Same algorithm in `lib/services/purchase_normalizer.dart` and
  `scripts/purchase_names.py`.

## Project layout

```
lib/
  main.dart                    Supabase init, local DB init, app entry
  app_theme.dart                Colors, text styles, shared decorations
  models/                       Todo, TodoCategory, Purchase, ReceiptJob, ...
  screens/                       One file per tab/screen (home_shell.dart is the
                                 bottom-nav shell wiring the six tabs together)
  services/                      Supabase access, local DB/offline sync,
                                 purchase categorizer + standard names
  utils/, widgets/               Small shared helpers/components
migrations/                     Numbered SQL files, applied by hand and in order
scripts/                        One-off maintenance/import scripts
test/                           Unit tests
```

## Getting started

1. Install the Flutter SDK matching `environment.sdk` in `pubspec.yaml`.
2. `flutter pub get`
3. Apply any not-yet-applied files under `migrations/` in order, via the
   Supabase SQL editor for the project referenced in `lib/main.dart`.
4. `flutter run` (pick a device/platform when prompted).

## Testing

```
flutter test
```

Covers the receipt CSV parser (`test/receipt_csv_parser_test.dart`), which
handles the vision model's CSV quirks: alternate delimiters, decimal-comma
values, and `DD/MM/YYYY` date normalization.

## Scripts

- `scripts/csv_to_purchases_sql.py` — converts an ad-hoc purchases CSV export
  into a SQL script that inserts rows into `public.purchases` (forward-fills
  blank dates, handles Brazilian decimal-comma values, and matches category
  names against the user's existing `purchase_categories`). Run with `-h` for
  usage.
- `scripts/nutrition_report_to_sql.py` — paste a "Relatório completo" page
  from the SR25 food composition table (UNIFESP) and it writes
  `migrations/nutrition/<alimento>.sql`, ready to run in the SQL editor.
  It reads the nutrient catalog straight out of `migrations/` so it cannot
  drift from the database, maps the Portuguese labels to `nutrient_id`s,
  converts between mass units when the report disagrees with the catalog,
  and refuses to guess: an unrecognised nutrient is reported and left out
  rather than matched to something close. Food ids are a `uuid5` of the
  name, so re-running a report updates the same row instead of duplicating
  it. Run with `-h` for usage.

- `scripts/receitas/` — backs the `/receitas` Claude Code command
  (`~/.claude/commands/receitas.md`). `fetch_pantry.py` reads the latest
  day of `pantry_items` (filled by "Guardar o que há na cozinha" in Notas
  de voz, migration 042) with the transcriber's service role key;
  Claude writes three recipes and 2–3 juice ideas from it as
  `receitas.json`, and `render.py`
  validates that and prints an A4 sheet (HTML + PDF via headless Chrome)
  in the style of `web/print.html` into `receitas_impressas/<date>/`.

## Deploying

- Deploying the web app. It is the same `lib/main.dart` as the phone;
  the tools a browser can't run (product scanner, accelerometer, GPS
  tracker, relays, receipt burst, voice notes) are hidden behind
  `kIsWeb`, and the SQLite cache runs in memory there, so nothing is
  stored in the browser.

```bash
python scripts/build_web.py
firebase deploy --only hosting
```

- The printable A4 todo sheet is `web/print.html` (plain HTML + supabase-js,
  no Flutter). The web build copies it, so it is served at `/print.html`;
  it also works opened straight from disk. Its "Notícias" come through the
  `news` Edge Function (the g1 feed has no CORS headers); deploy it once
  with `supabase functions deploy news --project-ref jixjuabvprbyupmaqtma`.
