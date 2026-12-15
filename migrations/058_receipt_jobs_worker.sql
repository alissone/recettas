-- Receipt OCR moves to the PC worker (transcriber/worker.py, receipt_task),
-- which reads the photo with the local Qwen4 35B-A3B (vision) instead of the
-- app calling a llama-server over Tailscale.
--
-- The app's "Processar" button sets status = 'requested'; the worker claims
-- it ('processing'), inserts the purchases and sets 'done' / 'error'.
-- error_message on a 'done' job is a warning (e.g. the items don't add up to
-- the receipt's total), not a failure.

alter table public.receipt_jobs drop constraint if exists receipt_jobs_status_check;
alter table public.receipt_jobs add constraint receipt_jobs_status_check
  check (status in ('queued', 'requested', 'processing', 'done', 'error'));

alter table public.receipt_jobs add column if not exists model_used text;

-- The worker listens for changes (realtime) to start right away.
do $$
begin
  alter publication supabase_realtime add table public.receipt_jobs;
exception when duplicate_object then null;
end $$;
