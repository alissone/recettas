-- Photos in the assistant chat, and receipts saved from it (on top of 058).
--
-- The app uploads the photos of a message to the private "bot-images"
-- bucket ("<user_id>/<chat_id>/<message_id>_<n>.jpg") and lists them in
-- bot_messages.image_paths. The worker sends them to a vision model (the
-- chat's own if it has vision - Qwen4, Claude - else VISION_MODEL).
--
-- save_receipt (assistant tool): the worker copies a photo into the
-- receipts bucket and queues a receipt_jobs row with bot_chat_id set, so it
-- goes through the same reading as Compras > Cupons; when it is done the
-- worker posts the saved items back in that chat (undoable).
--
-- Run 058 first (it adds the 'requested' status the chat's jobs use).

alter table public.bot_messages add column if not exists image_paths text[];

alter table public.receipt_jobs
  add column if not exists bot_chat_id uuid
    references public.bot_chats(id) on delete set null;

-- 10 MB per photo (the app sends ~1600 px JPEGs, well under 1 MB).
insert into storage.buckets (id, name, public, file_size_limit)
values ('bot-images', 'bot-images', false, 10485760)
on conflict (id) do nothing;

create policy "Users upload their bot images"
  on storage.objects for insert
  with check (
    bucket_id = 'bot-images'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "Users read their bot images"
  on storage.objects for select
  using (
    bucket_id = 'bot-images'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "Users delete their bot images"
  on storage.objects for delete
  using (
    bucket_id = 'bot-images'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- The inbox preview of a photo sent without text (047's trigger, plus that).
create or replace function public.bump_bot_chat()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.bot_chats
     set last_message = case
           when coalesce(new.content, '') = '' and new.image_paths is not null
             then '📷 Foto'
           else new.content
         end,
         last_message_at = new.created_at,
         last_role = new.role,
         updated_at = now()
   where id = new.chat_id;
  return new;
end;
$$;
