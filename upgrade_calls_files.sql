-- Обновление существующей базы мессенджера. Выполните целиком в SQL Editor.
alter table public.messages add column if not exists file_path text;
alter table public.messages add column if not exists file_name text;
alter table public.messages add column if not exists file_type text;

-- Путь файла строго привязан к комнате и отправителю. Тексты старых сообщений сохраняются.
alter table public.messages drop constraint if exists messages_file_valid;
alter table public.messages add constraint messages_file_valid check (
  (file_path is null and file_name is null and file_type is null) or
  (file_path is not null and file_name is not null and file_type is not null
   and file_path ~ ('^' || room_id::text || '/' || sender_id::text || '/[0-9a-f-]+$')
   and char_length(file_name) between 1 and 255 and char_length(file_type) <= 100)
);

insert into storage.buckets (id, name, public, file_size_limit)
values ('chat-files', 'chat-files', false, 26214400)
on conflict (id) do update set public = false, file_size_limit = 26214400;

-- Осторожно преобразуем сегмент пути, чтобы посторонние файлы не вызывали ошибку cast.
create or replace function public.file_room_id(path text) returns uuid
language sql immutable set search_path = public as $$
  select case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then split_part(path, '/', 1)::uuid else null end;
$$;
drop policy if exists chat_files_read on storage.objects;
create policy chat_files_read on storage.objects for select to authenticated using (
  bucket_id = 'chat-files' and public.is_room_member(public.file_room_id(name))
);
drop policy if exists chat_files_insert on storage.objects;
create policy chat_files_insert on storage.objects for insert to authenticated with check (
  bucket_id = 'chat-files' and split_part(name, '/', 2) = auth.uid()::text
  and split_part(name, '/', 3) ~ '^[0-9a-f-]+$' and split_part(name, '/', 4) = ''
  and public.can_send_message(public.file_room_id(name))
);
drop policy if exists chat_files_delete on storage.objects;
create policy chat_files_delete on storage.objects for delete to authenticated using (
  bucket_id = 'chat-files' and split_part(name, '/', 2) = auth.uid()::text
  and public.can_send_message(public.file_room_id(name))
);

-- Сигнализация WebRTC: читать сигналы может только получатель, отправлять — только участник личного чата.
create table if not exists public.call_signals (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  call_id uuid not null,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('offer', 'answer', 'ice', 'hangup', 'decline')),
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.call_signals enable row level security;
drop policy if exists call_signals_read on public.call_signals;
create policy call_signals_read on public.call_signals for select to authenticated using (recipient_id = auth.uid() and public.is_room_member(room_id));
drop policy if exists call_signals_send on public.call_signals;
create policy call_signals_send on public.call_signals for insert to authenticated with check (
  sender_id = auth.uid() and recipient_id <> auth.uid() and public.is_room_member(room_id)
  and exists (select 1 from public.rooms r where r.id = room_id and r.type = 'direct')
  and exists (select 1 from public.room_members m where m.room_id = call_signals.room_id and m.user_id = recipient_id)
  and pg_column_size(payload) < 65536
);
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'call_signals') then
    alter publication supabase_realtime add table public.call_signals;
  end if;
end $$;
