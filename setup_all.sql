-- ТОЧКА: единая установка и обновление Supabase.
-- Выполняйте весь файл целиком в Supabase SQL Editor нужного проекта.
-- Новый проект: создаёт базовую схему. Существующий: сохраняет данные и применяет обновления.
-- Если базовая схема частично присутствует, выполнение остановится без изменений.
-- Всё выполняется одной транзакцией. Этот файл не развёртывает TURN Edge Function.
-- Создан автоматически: python3 scripts/build_setup_all.py
begin;

do $vste_bootstrap$
declare v_count integer;
begin
  if to_regclass('auth.users') is null or to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
    raise exception 'Нужен проект Supabase с доступными Auth и Storage';
  end if;
  if not exists(select 1 from pg_publication where pubname='supabase_realtime') then
    raise exception 'Не найдена публикация supabase_realtime';
  end if;
  select count(*) into v_count from unnest(array['profiles','rooms','room_members','messages']) n
    where to_regclass('public.' || n) is not null;
  if v_count = 0 then
    execute $vste_base$
-- Запускайте целиком в SQL Editor нового проекта Supabase.
create extension if not exists pgcrypto;

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nickname text not null check (char_length(trim(nickname)) between 2 and 40),
  created_at timestamptz not null default now()
);
create table public.rooms (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 1 and 80),
  type text not null check (type in ('direct', 'group', 'channel')),
  created_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table public.room_members (
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);
create table public.messages (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  content text not null check (char_length(trim(content)) between 1 and 4000),
  created_at timestamptz not null default now()
);
create index messages_room_created_idx on public.messages(room_id, created_at desc);
create index room_members_user_idx on public.room_members(user_id);

create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, nickname)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'nickname'), ''), split_part(new.email, '@', 1)), 40));
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
for each row execute function public.handle_new_user();

-- SECURITY DEFINER предотвращает рекурсию политик room_members.
create function public.is_room_member(p_room_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.room_members where room_id = p_room_id and user_id = auth.uid());
$$;
create function public.can_send_message(p_room_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.rooms r join public.room_members m on m.room_id = r.id
    where r.id = p_room_id and m.user_id = auth.uid()
      and (r.type <> 'channel' or r.created_by = auth.uid()));
$$;
revoke all on function public.is_room_member(uuid) from public, anon;
revoke all on function public.can_send_message(uuid) from public, anon;
grant execute on function public.is_room_member(uuid), public.can_send_message(uuid) to authenticated;

alter table public.profiles enable row level security;
alter table public.rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.messages enable row level security;
-- Профили доступны авторизованным пользователям для поиска и приглашения.
create policy "profiles_read" on public.profiles for select to authenticated using (true);
create policy "profiles_update_own" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create policy "rooms_read_members" on public.rooms for select to authenticated using (public.is_room_member(id));
create policy "members_read_members" on public.room_members for select to authenticated using (public.is_room_member(room_id));
create policy "messages_read_members" on public.messages for select to authenticated using (public.is_room_member(room_id));
create policy "messages_insert_members" on public.messages for insert to authenticated
  with check (sender_id = auth.uid() and public.can_send_message(room_id));

-- Создание комнаты и участников атомарно; прямые чаты не дублируются.
create function public.create_room(p_type text, p_name text, p_members uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_members uuid[]; v_other uuid;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  if p_type is null or p_type not in ('direct', 'group', 'channel') then raise exception 'Неверный тип комнаты'; end if;
  select coalesce(array_agg(distinct x), array[]::uuid[]) into v_members
    from unnest(coalesce(p_members, array[]::uuid[])) x where x is not null and x <> v_uid;
  if cardinality(v_members) > 100 then raise exception 'Максимум 100 приглашённых'; end if;
  if exists(select 1 from unnest(v_members) x where not exists(select 1 from public.profiles where id = x)) then
    raise exception 'Пользователь не найден';
  end if;
  if p_type = 'direct' then
    if cardinality(v_members) <> 1 then raise exception 'Выберите одного собеседника'; end if;
    v_other := v_members[1];
    perform pg_advisory_xact_lock(hashtextextended(least(v_uid::text, v_other::text) || greatest(v_uid::text, v_other::text), 0));
    select r.id into v_id from public.rooms r
      where r.type = 'direct' and exists(select 1 from public.room_members where room_id = r.id and user_id = v_uid)
      and exists(select 1 from public.room_members where room_id = r.id and user_id = v_other) limit 1;
    if v_id is not null then return v_id; end if;
    p_name := 'Личный чат';
  elsif char_length(trim(coalesce(p_name, ''))) not between 1 and 80 then
    raise exception 'Название должно содержать от 1 до 80 символов';
  end if;
  insert into public.rooms(name, type, created_by) values(trim(p_name), p_type, v_uid) returning id into v_id;
  insert into public.room_members(room_id, user_id) values(v_id, v_uid);
  insert into public.room_members(room_id, user_id) select v_id, x from unnest(v_members) x;
  return v_id;
end $$;
revoke all on function public.create_room(text, text, uuid[]) from public, anon;
grant execute on function public.create_room(text, text, uuid[]) to authenticated;

-- Добавляем таблицы в публикацию, если их ещё нет.
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages') then
    alter publication supabase_realtime add table public.messages;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'room_members') then
    alter publication supabase_realtime add table public.room_members;
  end if;
end $$;

$vste_base$;
  elsif v_count <> 4 then
    raise exception 'Базовая схема создана частично. Остановлено без изменений: проверьте profiles, rooms, room_members и messages.';
  elsif to_regprocedure('public.is_room_member(uuid)') is null
     or to_regprocedure('public.can_send_message(uuid)') is null
     or to_regprocedure('public.create_room(text,text,uuid[])') is null then
    raise exception 'Базовые таблицы есть, но не найдены функции исходной схемы. Остановлено без изменений.';
  end if;
end
$vste_bootstrap$;

-- ===== upgrade_calls_files.sql =====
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

-- ===== upgrade_channel_members.sql =====
-- Выполните в SQL Editor существующего проекта после supabase.sql.
-- Функция не удаляет пользователей, сообщения или комнаты.
create or replace function public.add_channel_members(p_room_id uuid, p_members uuid[])
returns integer
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_members uuid[];
  v_existing integer;
  v_new integer;
  v_added integer;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  -- Блокируем строку, чтобы параллельные приглашения не превысили лимит.
  perform 1 from public.rooms
    where id = p_room_id and type = 'channel' and created_by = v_uid
    for update;
  if not found then raise exception 'Добавлять участников может только создатель канала'; end if;

  select coalesce(array_agg(distinct x), array[]::uuid[]) into v_members
    from unnest(coalesce(p_members, array[]::uuid[])) x
    where x is not null and x <> v_uid;
  if cardinality(v_members) = 0 then raise exception 'Выберите пользователей'; end if;
  if cardinality(v_members) > 100 then raise exception 'За один раз можно пригласить не более 100 пользователей'; end if;
  if exists (select 1 from unnest(v_members) x
    where not exists (select 1 from public.profiles where id = x)) then
    raise exception 'Пользователь не найден';
  end if;
  select count(*) into v_existing from public.room_members where room_id = p_room_id;
  select count(*) into v_new from unnest(v_members) x
    where not exists (select 1 from public.room_members where room_id = p_room_id and user_id = x);
  if v_existing + v_new > 101 then raise exception 'В канале может быть не более 101 участника, включая создателя'; end if;
  insert into public.room_members (room_id, user_id)
    select p_room_id, x from unnest(v_members) x
    on conflict (room_id, user_id) do nothing;
  get diagnostics v_added = row_count;
  return v_added;
end;
$$;
revoke all on function public.add_channel_members(uuid, uuid[]) from public, anon;
grant execute on function public.add_channel_members(uuid, uuid[]) to authenticated;

-- ===== upgrade_channel_roles.sql =====
-- Выполните в Supabase SQL Editor после основной схемы и upgrade_channel_members.sql.
-- Существующие участники сохраняются и получают роль member.
alter table public.room_members add column if not exists role text not null default 'member';
alter table public.room_members drop constraint if exists room_members_role_check;
alter table public.room_members add constraint room_members_role_check check (role in ('member', 'admin'));

-- Политика сообщений и политика загрузки файлов уже используют эту функцию.
create or replace function public.can_send_message(p_room_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.rooms r
    join public.room_members m on m.room_id = r.id
    where r.id = p_room_id and m.user_id = auth.uid()
      and (r.type <> 'channel' or r.created_by = auth.uid() or m.role = 'admin')
  );
$$;

-- Только создатель может назначать и снимать администраторов.
create or replace function public.set_channel_admin(p_room_id uuid, p_user_id uuid, p_is_admin boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  perform 1 from public.rooms where id = p_room_id and type = 'channel' and created_by = v_uid for update;
  if not found then raise exception 'Назначать администраторов может только создатель канала'; end if;
  if p_user_id is null or p_user_id = v_uid or p_is_admin is null then raise exception 'Неверный участник или роль'; end if;
  update public.room_members set role = case when p_is_admin then 'admin' else 'member' end
    where room_id = p_room_id and user_id = p_user_id;
  if not found then raise exception 'Участник не найден'; end if;
end;
$$;

-- Создатель удаляет любого, кроме себя; администратор — только обычных участников.
create or replace function public.remove_channel_member(p_room_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_owner uuid; v_actor_role text; v_target_role text;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  select created_by into v_owner from public.rooms where id = p_room_id and type = 'channel' for update;
  if not found then raise exception 'Канал не найден'; end if;
  select role into v_actor_role from public.room_members where room_id = p_room_id and user_id = v_uid;
  if v_actor_role is null or (v_uid <> v_owner and v_actor_role <> 'admin') then
    raise exception 'Недостаточно прав для удаления участников';
  end if;
  if p_user_id is null or p_user_id = v_owner or p_user_id = v_uid then raise exception 'Нельзя удалить создателя или самого себя'; end if;
  select role into v_target_role from public.room_members where room_id = p_room_id and user_id = p_user_id;
  if v_target_role is null then raise exception 'Участник не найден'; end if;
  if v_uid <> v_owner and v_target_role = 'admin' then raise exception 'Администратор не может удалить другого администратора'; end if;
  delete from public.room_members where room_id = p_room_id and user_id = p_user_id;
end;
$$;
revoke all on function public.set_channel_admin(uuid, uuid, boolean) from public, anon;
revoke all on function public.remove_channel_member(uuid, uuid) from public, anon;
grant execute on function public.set_channel_admin(uuid, uuid, boolean) to authenticated;
grant execute on function public.remove_channel_member(uuid, uuid) to authenticated;

-- ===== upgrade_profile_customization.sql =====
-- Выполните целиком в SQL Editor после основной схемы. Старые аккаунты и чаты сохраняются.
alter table public.profiles add column if not exists username text;
alter table public.profiles add column if not exists avatar_color text not null default '#7775f8';
alter table public.profiles add column if not exists accent_color text not null default '#7775f8';
alter table public.profiles drop constraint if exists profiles_username_format;
alter table public.profiles add constraint profiles_username_format check (username is null or username ~ '^[a-z0-9_]{3,24}$');
alter table public.profiles drop constraint if exists profiles_avatar_color_format;
alter table public.profiles add constraint profiles_avatar_color_format check (avatar_color ~ '^#[0-9a-fA-F]{6}$');
alter table public.profiles drop constraint if exists profiles_accent_color_format;
alter table public.profiles add constraint profiles_accent_color_format check (accent_color ~ '^#[0-9a-fA-F]{6}$');
create unique index if not exists profiles_username_unique on public.profiles (username) where username is not null;

-- Новые аккаунты сохраняют имя пользователя из регистрации. Старые могут выбрать его в профиле.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_nickname text; v_username text;
begin
  v_nickname := left(coalesce(nullif(trim(new.raw_user_meta_data->>'nickname'), ''), split_part(coalesce(new.email, ''), '@', 1)), 40);
  if char_length(trim(v_nickname)) < 2 then v_nickname := 'Участник'; end if;
  v_username := nullif(lower(trim(new.raw_user_meta_data->>'username')), '');
  insert into public.profiles(id, nickname, username) values (new.id, v_nickname, v_username);
  return new;
end $$;

-- Дополнительные публичные поля профиля; существующие данные не изменяются.
alter table public.profiles add column if not exists bio text not null default '';
alter table public.profiles add column if not exists banner_color text not null default '#59233c';
alter table public.profiles drop constraint if exists profiles_bio_length;
alter table public.profiles add constraint profiles_bio_length check (char_length(bio) <= 500);
alter table public.profiles drop constraint if exists profiles_banner_color_format;
alter table public.profiles add constraint profiles_banner_color_format check (banner_color ~ '^#[0-9a-fA-F]{6}$');

-- ===== upgrade_profile_avatars.sql =====
-- Выполните после upgrade_profile_customization.sql. Существующие профили сохраняются.
alter table public.profiles add column if not exists avatar_path text;
alter table public.profiles drop constraint if exists profiles_avatar_path_check;
alter table public.profiles add constraint profiles_avatar_path_check check (
  avatar_path is null or avatar_path ~ ('^' || id::text || '/[0-9a-f-]+$')
);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-avatars', 'profile-avatars', false, 3145728, array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do update set public = false, file_size_limit = 3145728,
  allowed_mime_types = array['image/jpeg','image/png','image/webp','image/gif'];

drop policy if exists profile_avatars_read on storage.objects;
create policy profile_avatars_read on storage.objects for select to authenticated
using (bucket_id = 'profile-avatars');
drop policy if exists profile_avatars_insert on storage.objects;
create policy profile_avatars_insert on storage.objects for insert to authenticated with check (
  bucket_id = 'profile-avatars' and split_part(name, '/', 1) = auth.uid()::text
  and split_part(name, '/', 2) ~ '^[0-9a-f-]+$' and split_part(name, '/', 3) = ''
);
drop policy if exists profile_avatars_delete on storage.objects;
create policy profile_avatars_delete on storage.objects for delete to authenticated using (
  bucket_id = 'profile-avatars' and split_part(name, '/', 1) = auth.uid()::text
);

-- ===== upgrade_group_calls.sql =====
-- Выполните в SQL Editor после upgrade_calls_files.sql. Существующие звонки и данные сохраняются.
alter table public.call_signals drop constraint if exists call_signals_kind_check;
alter table public.call_signals add constraint call_signals_kind_check check (kind in (
  'offer', 'answer', 'ice', 'hangup', 'decline',
  'group_invite', 'group_join', 'group_presence', 'group_offer', 'group_answer',
  'group_ice', 'group_leave', 'group_decline'
));

-- Сигналы возможны только между участниками соответствующего личного чата или группы.
drop policy if exists call_signals_send on public.call_signals;
create policy call_signals_send on public.call_signals for insert to authenticated with check (
  sender_id = auth.uid() and recipient_id <> auth.uid() and public.is_room_member(room_id)
  and exists (
    select 1 from public.rooms r where r.id = call_signals.room_id and (
      (r.type = 'direct' and call_signals.kind in ('offer','answer','ice','hangup','decline'))
      or (r.type = 'group' and call_signals.kind in ('group_invite','group_join','group_presence','group_offer','group_answer','group_ice','group_leave','group_decline')
       and (select count(*) from public.room_members gm where gm.room_id = r.id) between 2 and 4)
    )
  )
  and exists (select 1 from public.room_members m where m.room_id = call_signals.room_id and m.user_id = recipient_id)
  and pg_column_size(payload) < 65536
);

-- ===== upgrade_communities.sql =====
-- Выполните после upgrade_channel_roles.sql. Существующие каналы не изменяются.

create table if not exists public.communities (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 1 and 80),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table if not exists public.community_members (
  community_id uuid not null references public.communities(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  primary key (community_id,user_id)
);
create table if not exists public.community_channels (
  community_id uuid not null references public.communities(id) on delete cascade,
  room_id uuid primary key references public.rooms(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.communities enable row level security;
alter table public.community_members enable row level security;
alter table public.community_channels enable row level security;
-- Чтение через функцию ограничено участниками. Прямых политик записи нет.
create or replace function public.list_my_communities() returns jsonb
language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,
    'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at, cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb)) order by c.created_at), '[]'::jsonb)
  from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.create_community_channel(p_community_id uuid,p_name text) returns uuid
language plpgsql security definer set search_path=public as $$
declare v_room uuid; v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or v_owner is distinct from auth.uid() then raise exception 'Создавать каналы может только владелец сообщества'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  if (select count(*) from public.community_channels where community_id=p_community_id) >= 50 then raise exception 'Не более 50 каналов в сообществе'; end if;
  insert into public.rooms(name,type,created_by) values(trim(p_name),'channel',v_owner) returning id into v_room;
  insert into public.community_channels(community_id,room_id) values(p_community_id,v_room);
  insert into public.room_members(room_id,user_id) select v_room,user_id from public.community_members where community_id=p_community_id;
  return v_room;
end $$;
create or replace function public.create_community(p_name text) returns uuid
language plpgsql security definer set search_path=public as $$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  insert into public.communities(name,owner_id) values(trim(p_name),auth.uid()) returning id into v_id;
  insert into public.community_members values(v_id,auth.uid());
  perform public.create_community_channel(v_id,'общий');
  return v_id;
end $$;
create or replace function public.add_community_members(p_community_id uuid,p_members uuid[]) returns integer
language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_members uuid[]; v_added integer;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or v_owner is distinct from auth.uid() then raise exception 'Приглашать может только владелец сообщества'; end if;
  select coalesce(array_agg(distinct x),array[]::uuid[]) into v_members from unnest(coalesce(p_members,array[]::uuid[])) x where x is not null;
  if cardinality(v_members)=0 or cardinality(v_members)>100 then raise exception 'Выберите от 1 до 100 пользователей'; end if;
  if exists(select 1 from unnest(v_members) x where not exists(select 1 from public.profiles where id=x)) then raise exception 'Пользователь не найден'; end if;
  if (select count(*) from public.community_members where community_id=p_community_id) + (select count(*) from unnest(v_members) x where not exists(select 1 from public.community_members where community_id=p_community_id and user_id=x)) > 101 then raise exception 'Не более 101 участника'; end if;
  insert into public.community_members(community_id,user_id) select p_community_id,x from unnest(v_members) x on conflict do nothing;
  get diagnostics v_added = row_count;
  insert into public.room_members(room_id,user_id) select cc.room_id,x from public.community_channels cc cross join unnest(v_members) x where cc.community_id=p_community_id on conflict do nothing;
  return v_added;
end $$;
-- Старые функции управления каналами не должны менять участников отдельного канала сервера.
do $$ begin
  if to_regprocedure('public.add_channel_members_legacy(uuid,uuid[])') is null then alter function public.add_channel_members(uuid,uuid[]) rename to add_channel_members_legacy; end if;
  if to_regprocedure('public.remove_channel_member_legacy(uuid,uuid)') is null then alter function public.remove_channel_member(uuid,uuid) rename to remove_channel_member_legacy; end if;
  if to_regprocedure('public.set_channel_admin_legacy(uuid,uuid,boolean)') is null then alter function public.set_channel_admin(uuid,uuid,boolean) rename to set_channel_admin_legacy; end if;
end $$;
revoke all on function public.add_channel_members_legacy(uuid,uuid[]), public.remove_channel_member_legacy(uuid,uuid), public.set_channel_admin_legacy(uuid,uuid,boolean) from public, anon, authenticated;
create or replace function public.add_channel_members(p_room_id uuid,p_members uuid[]) returns integer language plpgsql security definer set search_path=public as $$ begin
  if exists(select 1 from public.community_channels where room_id=p_room_id) then raise exception 'Приглашайте участников в сообщество'; end if;
  return public.add_channel_members_legacy(p_room_id,p_members);
end $$;
create or replace function public.remove_channel_member(p_room_id uuid,p_user_id uuid) returns void language plpgsql security definer set search_path=public as $$ begin
  if exists(select 1 from public.community_channels where room_id=p_room_id) then raise exception 'Участники управляются на уровне сообщества'; end if;
  perform public.remove_channel_member_legacy(p_room_id,p_user_id);
end $$;
create or replace function public.set_channel_admin(p_room_id uuid,p_user_id uuid,p_is_admin boolean) returns void language plpgsql security definer set search_path=public as $$ begin
  if exists(select 1 from public.community_channels where room_id=p_room_id) then raise exception 'Роли отдельных каналов сообщества не поддерживаются'; end if;
  perform public.set_channel_admin_legacy(p_room_id,p_user_id,p_is_admin);
end $$;
create or replace function public.can_send_message(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.rooms r join public.room_members m on m.room_id=r.id where r.id=p_room_id and m.user_id=auth.uid()
    and (r.type <> 'channel' or r.created_by=auth.uid() or m.role='admin' or exists(select 1 from public.community_channels cc join public.community_members cm on cm.community_id=cc.community_id where cc.room_id=r.id and cm.user_id=auth.uid())));
$$;
revoke all on function public.list_my_communities(), public.create_community(text), public.create_community_channel(uuid,text), public.add_community_members(uuid,uuid[]), public.add_channel_members(uuid,uuid[]), public.remove_channel_member(uuid,uuid), public.set_channel_admin(uuid,uuid,boolean) from public, anon;
grant execute on function public.list_my_communities(), public.create_community(text), public.create_community_channel(uuid,text), public.add_community_members(uuid,uuid[]), public.add_channel_members(uuid,uuid[]), public.remove_channel_member(uuid,uuid), public.set_channel_admin(uuid,uuid,boolean) to authenticated;

-- ===== upgrade_community_settings_deletion.sql =====
-- Выполните после upgrade_communities.sql. Данные не удаляются при установке.

alter table public.communities add column if not exists description text not null default '';
alter table public.communities add column if not exists avatar_path text;
alter table public.communities drop constraint if exists communities_description_length;
alter table public.communities add constraint communities_description_length check (char_length(description) <= 500);
alter table public.communities drop constraint if exists communities_avatar_path_check;
alter table public.communities add constraint communities_avatar_path_check check (avatar_path is null or avatar_path ~ ('^' || owner_id::text || '/[0-9a-f-]+$'));

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,
    'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
  from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.update_community_settings(p_community_id uuid,p_name text,p_description text,p_avatar_path text) returns void
language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  if p_description is null or char_length(p_description)>500 then raise exception 'Описание не должно превышать 500 символов'; end if;
  if p_avatar_path is not null and (p_avatar_path !~ ('^' || auth.uid()::text || '/[0-9a-f-]+$') or not exists(select 1 from storage.objects where bucket_id='profile-avatars' and name=p_avatar_path)) then raise exception 'Иконка не найдена'; end if;
  update public.communities set name=trim(p_name),description=trim(p_description),avatar_path=p_avatar_path where id=p_community_id and owner_id=auth.uid();
  if not found then raise exception 'Изменять сообщество может только владелец'; end if;
end $$;
-- Личный чат может удалить любой его участник; группу — только создатель.
create or replace function public.delete_conversation(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_type text; v_owner uuid;
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  select type,created_by into v_type,v_owner from public.rooms where id=p_room_id for update;
  if not found or v_type not in ('direct','group') or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Чат не найден или нет доступа'; end if;
  if v_type='group' and v_owner<>auth.uid() then raise exception 'Удалить группу может только её создатель'; end if;
  delete from public.rooms where id=p_room_id;
end $$;
create or replace function public.delete_community_channel(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_community uuid; v_owner uuid;
begin
  select cc.community_id into v_community from public.community_channels cc where cc.room_id=p_room_id;
  if v_community is null then raise exception 'Канал не найден'; end if;
  select owner_id into v_owner from public.communities where id=v_community for update;
  if v_owner is distinct from auth.uid() or auth.uid() is null then raise exception 'Удалить канал может только владелец сообщества'; end if;
  delete from public.rooms where id=p_room_id and exists(select 1 from public.community_channels where community_id=v_community and room_id=p_room_id);
  if not found then raise exception 'Канал не найден'; end if;
end $$;
create or replace function public.delete_community(p_community_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or v_owner is distinct from auth.uid() or auth.uid() is null then raise exception 'Удалить сообщество может только владелец'; end if;
  delete from public.rooms where id in (select room_id from public.community_channels where community_id=p_community_id);
  delete from public.communities where id=p_community_id;
end $$;
revoke all on function public.update_community_settings(uuid,text,text,text), public.delete_conversation(uuid), public.delete_community_channel(uuid), public.delete_community(uuid) from public,anon;
grant execute on function public.update_community_settings(uuid,text,text,text), public.delete_conversation(uuid), public.delete_community_channel(uuid), public.delete_community(uuid) to authenticated;

-- ===== upgrade_voice_invites.sql =====
-- Выполнить после upgrade_group_calls.sql, upgrade_communities.sql и upgrade_community_settings_deletion.sql.

create table if not exists public.community_voice_channels (
  community_id uuid not null references public.communities(id) on delete cascade,
  room_id uuid primary key references public.rooms(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table if not exists public.community_invites (
  token uuid primary key default gen_random_uuid(),
  community_id uuid not null references public.communities(id) on delete cascade,
  expires_at timestamptz not null
);
create table if not exists public.voice_sessions (
  room_id uuid not null references public.community_voice_channels(room_id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  session_id uuid not null,
  expires_at timestamptz not null,
  primary key(room_id,user_id)
);
alter table public.community_voice_channels enable row level security;
alter table public.community_invites enable row level security;
alter table public.voice_sessions enable row level security;

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,
    'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
    'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
  from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.create_community_voice(p_community_id uuid,p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_room uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Создавать голосовые каналы может только владелец'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  if (select count(*) from public.community_voice_channels where community_id=p_community_id)>=20 then raise exception 'Не более 20 голосовых каналов'; end if;
  insert into public.rooms(name,type,created_by) values(trim(p_name),'group',v_owner) returning id into v_room;
  insert into public.community_voice_channels(community_id,room_id) values(p_community_id,v_room);
  insert into public.room_members(room_id,user_id) select v_room,user_id from public.community_members where community_id=p_community_id;
  return v_room;
end $$;
-- Приглашение также добавляет нового участника во все голосовые комнаты.
create or replace function public.sync_community_voice_members() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into public.room_members(room_id,user_id) select room_id,new.user_id from public.community_voice_channels where community_id=new.community_id on conflict do nothing;
  return new;
end $$;
drop trigger if exists community_voice_sync on public.community_members;
create trigger community_voice_sync after insert on public.community_members for each row execute function public.sync_community_voice_members();
create or replace function public.create_community_invite(p_community_id uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_token uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Создавать приглашения может только владелец'; end if;
  delete from public.community_invites where community_id=p_community_id;
  insert into public.community_invites(community_id,expires_at) values(p_community_id,now()+interval '7 days') returning token into v_token;
  return v_token;
end $$;
create or replace function public.join_community_invite(p_token uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_community uuid;
begin
  if auth.uid() is null then raise exception 'Для вступления войдите в аккаунт'; end if;
  select community_id into v_community from public.community_invites where token=p_token and expires_at>now();
  if v_community is null then raise exception 'Приглашение недействительно или истекло'; end if;
  perform 1 from public.communities where id=v_community for update;
  -- Проверяем повторно после блокировки: владелец мог отозвать ссылку.
  if not exists(select 1 from public.community_invites where token=p_token and community_id=v_community and expires_at>now()) then raise exception 'Приглашение недействительно или истекло'; end if;
  if not exists(select 1 from public.community_members where community_id=v_community and user_id=auth.uid()) then
    if (select count(*) from public.community_members where community_id=v_community)>=101 then raise exception 'Сообщество заполнено'; end if;
    insert into public.community_members(community_id,user_id) values(v_community,auth.uid());
    insert into public.room_members(room_id,user_id) select room_id,auth.uid() from public.community_channels where community_id=v_community on conflict do nothing;
  end if;
  return v_community;
end $$;
-- Лимит до четырёх одновременно. Блокировка канала делает проверку атомарной.
create or replace function public.join_voice_channel(p_room_id uuid,p_session_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null or p_session_id is null then raise exception 'Требуется авторизация'; end if;
  perform 1 from public.community_voice_channels where room_id=p_room_id for update;
  if not found or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Нет доступа к голосовому каналу'; end if;
  delete from public.voice_sessions where room_id=p_room_id and expires_at<=now();
  if exists(select 1 from public.voice_sessions where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Вы уже вошли в этот канал на другом устройстве'; end if;
  if (select count(*) from public.voice_sessions where room_id=p_room_id)>=4 then raise exception 'В голосовом канале уже 4 участника'; end if;
  insert into public.voice_sessions values(p_room_id,auth.uid(),p_session_id,now()+interval '90 seconds');
  return public.voice_channel_roster(p_room_id);
end $$;
create or replace function public.voice_channel_roster(p_room_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  if auth.uid() is null or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Нет доступа к голосовому каналу'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',s.user_id,'name',p.nickname,'profile',jsonb_build_object('nickname',p.nickname,'avatar_color',p.avatar_color,'avatar_path',p.avatar_path))) from public.voice_sessions s join public.profiles p on p.id=s.user_id where s.room_id=p_room_id and s.expires_at>now()),'[]'::jsonb);
end $$;
create or replace function public.heartbeat_voice_channel(p_room_id uuid,p_session_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
begin
  update public.voice_sessions set expires_at=now()+interval '90 seconds' where room_id=p_room_id and user_id=auth.uid() and session_id=p_session_id and expires_at>now() and exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid());
  if not found then raise exception 'Подключение к голосовому каналу истекло'; end if;
  return public.voice_channel_roster(p_room_id);
end $$;
create or replace function public.leave_voice_channel(p_room_id uuid,p_session_id uuid) returns void language sql security definer set search_path=public as $$
  delete from public.voice_sessions where room_id=p_room_id and user_id=auth.uid() and session_id=p_session_id;
$$;
create or replace function public.voice_signal_allowed(p_room_id uuid,p_recipient uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.voice_sessions a join public.voice_sessions b on a.room_id=b.room_id where a.room_id=p_room_id and a.user_id=auth.uid() and b.user_id=p_recipient and a.expires_at>now() and b.expires_at>now());
$$;
create or replace function public.is_community_voice(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from public.community_voice_channels where room_id=p_room_id); $$;
drop policy if exists call_signals_send on public.call_signals;
create policy call_signals_send on public.call_signals for insert to authenticated with check (
 sender_id=auth.uid() and recipient_id<>auth.uid() and public.is_room_member(room_id)
 and exists(select 1 from public.room_members m where m.room_id=call_signals.room_id and m.user_id=recipient_id)
 and exists(select 1 from public.rooms r where r.id=call_signals.room_id and (
   (r.type='direct' and call_signals.kind in ('offer','answer','ice','hangup','decline')) or
   (r.type='group' and not public.is_community_voice(r.id) and call_signals.kind in ('group_invite','group_join','group_presence','group_offer','group_answer','group_ice','group_leave','group_decline') and (select count(*) from public.room_members gm where gm.room_id=r.id) between 2 and 4)
   or (r.type='group' and call_signals.kind in ('group_join','group_presence','group_offer','group_answer','group_ice','group_leave') and public.voice_signal_allowed(r.id,recipient_id))
 )) and pg_column_size(payload)<65536
);
create or replace function public.delete_community_voice(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_owner uuid;
begin
  select community_id into v_id from public.community_voice_channels where room_id=p_room_id;
  select owner_id into v_owner from public.communities where id=v_id for update;
  if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Удалить канал может только владелец'; end if;
  delete from public.rooms where id=p_room_id and exists(select 1 from public.community_voice_channels where room_id=p_room_id and community_id=v_id);
  if not found then raise exception 'Канал не найден'; end if;
end $$;
create or replace function public.delete_community(p_community_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Удалить сообщество может только владелец'; end if;
  delete from public.rooms where id in (select room_id from public.community_channels where community_id=p_community_id union select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.communities where id=p_community_id;
end $$;
revoke all on function public.create_community_voice(uuid,text), public.create_community_invite(uuid), public.join_community_invite(uuid), public.join_voice_channel(uuid,uuid), public.voice_channel_roster(uuid), public.heartbeat_voice_channel(uuid,uuid), public.leave_voice_channel(uuid,uuid), public.voice_signal_allowed(uuid,uuid), public.delete_community_voice(uuid), public.sync_community_voice_members(), public.is_community_voice(uuid) from public,anon;
grant execute on function public.create_community_voice(uuid,text), public.create_community_invite(uuid), public.join_community_invite(uuid), public.join_voice_channel(uuid,uuid), public.voice_channel_roster(uuid), public.heartbeat_voice_channel(uuid,uuid), public.leave_voice_channel(uuid,uuid), public.voice_signal_allowed(uuid,uuid), public.delete_community_voice(uuid), public.is_community_voice(uuid) to authenticated;

-- ===== upgrade_discord_features.sql =====
-- Выполните после upgrade_voice_invites.sql. Существующие сообщения и сообщества сохраняются.

alter table public.messages add column if not exists reply_to uuid references public.messages(id) on delete set null;
alter table public.messages add column if not exists edited_at timestamptz;
create table if not exists public.message_reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null check (emoji in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎')),
  primary key(message_id,user_id,emoji)
);
alter table public.message_reactions drop constraint if exists message_reactions_emoji_check;
alter table public.message_reactions add constraint message_reactions_emoji_check check (emoji in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎'));
alter table public.message_reactions enable row level security;
drop policy if exists reactions_read on public.message_reactions;
create policy reactions_read on public.message_reactions for select to authenticated using (
  exists(select 1 from public.messages m where m.id=message_id and public.is_room_member(m.room_id))
);
create or replace function public.validate_message_reply() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if TG_OP='INSERT' then new.edited_at := null; end if;
  if new.reply_to is not null and not exists(select 1 from public.messages where id=new.reply_to and room_id=new.room_id) then raise exception 'Сообщение для ответа не найдено в этом чате'; end if;
  return new;
end $$;
drop trigger if exists message_reply_check on public.messages;
create trigger message_reply_check before insert or update of reply_to,room_id on public.messages for each row execute function public.validate_message_reply();
create or replace function public.edit_message(p_message_id uuid,p_content text) returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null or p_content is null or char_length(trim(p_content)) not between 1 and 4000 then raise exception 'Введите сообщение длиной до 4000 символов'; end if;
  update public.messages set content=trim(p_content),edited_at=now() where id=p_message_id and sender_id=auth.uid() and public.can_send_message(room_id);
  if not found then raise exception 'Редактировать можно только свои сообщения в доступном чате'; end if;
end $$;
-- Каждый участник может удалить только собственное сообщение для всех в доступной комнате.
create or replace function public.delete_own_message(p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  delete from public.messages where id=p_message_id and sender_id=auth.uid() and public.is_room_member(room_id);
  if not found then raise exception 'Сообщение не найдено или нет доступа'; end if;
end $$;
revoke all on function public.delete_own_message(uuid) from public,anon;
grant execute on function public.delete_own_message(uuid) to authenticated;
create or replace function public.toggle_message_reaction(p_message_id uuid,p_emoji text) returns boolean language plpgsql security definer set search_path=public as $$
declare v_added boolean;
begin
  if auth.uid() is null or p_emoji not in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎') or p_emoji is null then raise exception 'Недопустимая реакция'; end if;
  if not exists(select 1 from public.messages where id=p_message_id and public.is_room_member(room_id)) then raise exception 'Сообщение недоступно'; end if;
  if exists(select 1 from public.messages m join public.rooms r on r.id=m.room_id where m.id=p_message_id and r.type='direct' and not public.direct_contact_allowed(r.id)) then raise exception 'Действие недоступно'; end if;
  -- Блокировка исключает гонку двух переключений одного пользователя.
  perform 1 from public.messages where id=p_message_id for update;
  delete from public.message_reactions where message_id=p_message_id and user_id=auth.uid() and emoji=p_emoji;
  if found then return false; end if;
  insert into public.message_reactions(message_id,user_id,emoji) values(p_message_id,auth.uid(),p_emoji);
  return true;
end $$;
revoke all on function public.edit_message(uuid,text), public.toggle_message_reaction(uuid,text), public.validate_message_reply() from public,anon;
grant execute on function public.edit_message(uuid,text), public.toggle_message_reaction(uuid,text) to authenticated;
grant select on public.message_reactions to authenticated;
do $$ begin
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='message_reactions') then
    alter publication supabase_realtime add table public.message_reactions;
  end if;
end $$;

-- Простая роль администратора: владелец назначает администраторов, они могут удалять обычных участников.
alter table public.community_members add column if not exists role text not null default 'member';
alter table public.community_members drop constraint if exists community_members_role_check;
alter table public.community_members add constraint community_members_role_check check (role in ('member','admin'));
create or replace function public.list_community_members(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',m.user_id,'role',m.role,'name',p.nickname,'username',p.username,'avatar_path',p.avatar_path,'avatar_color',p.avatar_color) order by p.nickname) from public.community_members m join public.profiles p on p.id=m.user_id where m.community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.set_community_admin(p_community_id uuid,p_user_id uuid,p_admin boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Назначать администраторов может только владелец'; end if;
  if p_user_id is null or p_user_id=v_owner or p_admin is null then raise exception 'Неверный участник или роль'; end if;
  update public.community_members set role=case when p_admin then 'admin' else 'member' end where community_id=p_community_id and user_id=p_user_id;
  if not found then raise exception 'Участник не найден'; end if;
end $$;
create or replace function public.remove_community_member(p_community_id uuid,p_user_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_actor text; v_target text;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null then raise exception 'Сообщество недоступно'; end if;
  select role into v_actor from public.community_members where community_id=p_community_id and user_id=auth.uid();
  select role into v_target from public.community_members where community_id=p_community_id and user_id=p_user_id;
  if v_actor is null or (v_owner<>auth.uid() and v_actor<>'admin') then raise exception 'Недостаточно прав'; end if;
  if v_target is null or p_user_id=v_owner or p_user_id=auth.uid() or (v_owner<>auth.uid() and v_target='admin') then raise exception 'Нельзя удалить этого участника'; end if;
  delete from public.voice_sessions where user_id=p_user_id and room_id in (select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.room_members where user_id=p_user_id and room_id in (select room_id from public.community_channels where community_id=p_community_id union select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.community_members where community_id=p_community_id and user_id=p_user_id;
end $$;
revoke all on function public.list_community_members(uuid), public.set_community_admin(uuid,uuid,boolean), public.remove_community_member(uuid,uuid) from public,anon;
grant execute on function public.list_community_members(uuid), public.set_community_admin(uuid,uuid,boolean), public.remove_community_member(uuid,uuid) to authenticated;

-- ===== upgrade_friends.sql =====
-- Друзья и заявки. Выполните после upgrade_discord_features.sql. Чаты не удаляются.

create table if not exists public.friendships (
  user_low uuid not null references public.profiles(id) on delete cascade,
  user_high uuid not null references public.profiles(id) on delete cascade,
  requested_by uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','accepted')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_low,user_high),
  check (user_low < user_high),
  check (requested_by in (user_low,user_high))
);
alter table public.friendships enable row level security;
drop policy if exists friendships_read_participant on public.friendships;
create policy friendships_read_participant on public.friendships for select to authenticated using (auth.uid() in (user_low,user_high));
grant select on public.friendships to authenticated;
-- Закрытый список блокировок: запись только через функции ниже.
create table if not exists public.user_blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(blocker_id,blocked_id), check(blocker_id<>blocked_id)
);
alter table public.user_blocks enable row level security;
drop policy if exists user_blocks_read_own on public.user_blocks;
create policy user_blocks_read_own on public.user_blocks for select to authenticated using(blocker_id=auth.uid());
grant select on public.user_blocks to authenticated;
create or replace function public.has_block(p_one uuid,p_two uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.user_blocks where (blocker_id=p_one and blocked_id=p_two) or (blocker_id=p_two and blocked_id=p_one));
$$;
revoke all on function public.has_block(uuid,uuid) from public,anon,authenticated;
-- Запись только через проверяющие стороны функции.
create or replace function public.are_friends(p_one uuid,p_two uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.friendships where user_low=least(p_one,p_two) and user_high=greatest(p_one,p_two) and status='accepted');
$$;
create or replace function public.list_friendships() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'nickname',p.nickname,'username',p.username,'avatar_color',p.avatar_color,'avatar_path',p.avatar_path,
    'status',case when f.status='accepted' then 'friend' when f.requested_by=auth.uid() then 'outgoing' else 'incoming' end,
    'created_at',f.created_at,'updated_at',f.updated_at) order by f.updated_at desc),'[]'::jsonb)
  from public.friendships f join public.profiles p on p.id=case when f.user_low=auth.uid() then f.user_high else f.user_low end
  where auth.uid() is not null and auth.uid() in (f.user_low,f.user_high);
$$;
create or replace function public.send_friend_request(p_target uuid) returns text language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid(); v_low uuid; v_high uuid; v_existing public.friendships%rowtype;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  if p_target is null or p_target=v_uid then raise exception 'Нельзя добавить самого себя'; end if;
  if not exists(select 1 from public.profiles where id=p_target) then raise exception 'Пользователь не найден'; end if;
  v_low:=least(v_uid,p_target); v_high:=greatest(v_uid,p_target);
  perform pg_advisory_xact_lock(hashtextextended(v_low::text || v_high::text,0));
  if public.has_block(v_uid,p_target) then raise exception 'Действие недоступно'; end if;
  select * into v_existing from public.friendships where user_low=v_low and user_high=v_high for update;
  if found then
    if v_existing.status='accepted' then raise exception 'Вы уже друзья'; end if;
    if v_existing.requested_by=v_uid then raise exception 'Заявка уже отправлена'; end if;
    raise exception 'Этот пользователь уже отправил вам заявку — примите её во входящих';
  end if;
  insert into public.friendships(user_low,user_high,requested_by) values(v_low,v_high,v_uid);
  return 'pending';
end $$;
create or replace function public.send_friend_request_by_username(p_username text) returns text language plpgsql security definer set search_path=public as $$
declare v_target uuid; v_name text;
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  v_name:=lower(regexp_replace(trim(coalesce(p_username,'')),'^@',''));
  if v_name !~ '^[a-z0-9_]{3,24}$' then raise exception 'Введите корректное имя пользователя'; end if;
  select id into v_target from public.profiles where username=v_name;
  if v_target is null then raise exception 'Пользователь не найден'; end if;
  return public.send_friend_request(v_target);
end $$;
create or replace function public.respond_friend_request(p_target uuid,p_accept boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid(); v_low uuid; v_high uuid; v_existing public.friendships%rowtype;
begin
  if v_uid is null or p_target is null or p_target=v_uid or p_accept is null then raise exception 'Неверная заявка'; end if;
  v_low:=least(v_uid,p_target); v_high:=greatest(v_uid,p_target);
  perform pg_advisory_xact_lock(hashtextextended(v_low::text || v_high::text,0));
  if public.has_block(v_uid,p_target) then raise exception 'Действие недоступно'; end if;
  select * into v_existing from public.friendships where user_low=v_low and user_high=v_high for update;
  if not found or v_existing.status<>'pending' or v_existing.requested_by<>p_target then raise exception 'Входящая заявка не найдена'; end if;
  if p_accept then update public.friendships set status='accepted',updated_at=now() where user_low=v_low and user_high=v_high;
  else delete from public.friendships where user_low=v_low and user_high=v_high; end if;
end $$;
create or replace function public.remove_friendship(p_target uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid(); v_low uuid; v_high uuid; v_existing public.friendships%rowtype;
begin
  if v_uid is null or p_target is null or p_target=v_uid then raise exception 'Неверный пользователь'; end if;
  v_low:=least(v_uid,p_target); v_high:=greatest(v_uid,p_target);
  perform pg_advisory_xact_lock(hashtextextended(v_low::text || v_high::text,0));
  select * into v_existing from public.friendships where user_low=v_low and user_high=v_high for update;
  if not found or (v_existing.status='pending' and v_existing.requested_by<>v_uid) then raise exception 'Дружба или исходящая заявка не найдена'; end if;
  delete from public.friendships where user_low=v_low and user_high=v_high;
end $$;
-- Возвращаем старый личный чат даже без дружбы; создаём новый только между друзьями.
create or replace function public.create_room(p_type text,p_name text,p_members uuid[]) returns uuid language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid(); v_id uuid; v_members uuid[]; v_other uuid;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  if p_type is null or p_type not in ('direct','group','channel') then raise exception 'Неверный тип комнаты'; end if;
  select coalesce(array_agg(distinct x),array[]::uuid[]) into v_members from unnest(coalesce(p_members,array[]::uuid[])) x where x is not null and x<>v_uid;
  if cardinality(v_members)>100 then raise exception 'Максимум 100 приглашённых'; end if;
  if exists(select 1 from unnest(v_members) x where not exists(select 1 from public.profiles where id=x)) then raise exception 'Пользователь не найден'; end if;
  if p_type='direct' then
    if cardinality(v_members)<>1 then raise exception 'Выберите одного собеседника'; end if;
    v_other:=v_members[1];
    perform pg_advisory_xact_lock(hashtextextended(least(v_uid::text,v_other::text) || greatest(v_uid::text,v_other::text),0));
    select r.id into v_id from public.rooms r where r.type='direct' and exists(select 1 from public.room_members where room_id=r.id and user_id=v_uid) and exists(select 1 from public.room_members where room_id=r.id and user_id=v_other) limit 1;
    if v_id is not null then return v_id; end if;
    if public.has_block(v_uid,v_other) then raise exception 'Действие недоступно'; end if;
    if not public.are_friends(v_uid,v_other) then raise exception 'Новый личный чат можно создать только с другом'; end if;
    p_name:='Личный чат';
  elsif char_length(trim(coalesce(p_name,''))) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  insert into public.rooms(name,type,created_by) values(trim(p_name),p_type,v_uid) returning id into v_id;
  insert into public.room_members(room_id,user_id) values(v_id,v_uid);
  insert into public.room_members(room_id,user_id) select v_id,x from unnest(v_members) x;
  return v_id;
end $$;
revoke all on function public.are_friends(uuid,uuid),public.list_friendships(),public.send_friend_request(uuid),public.send_friend_request_by_username(text),public.respond_friend_request(uuid,boolean),public.remove_friendship(uuid),public.create_room(text,text,uuid[]) from public,anon;
grant execute on function public.list_friendships(),public.send_friend_request(uuid),public.send_friend_request_by_username(text),public.respond_friend_request(uuid,boolean),public.remove_friendship(uuid),public.create_room(text,text,uuid[]) to authenticated;
-- Не раскрываем отношения произвольной пары через прямой вызов; create_room работает как security definer.
revoke execute on function public.are_friends(uuid,uuid) from authenticated;
-- Публикуем только отдельные уведомления с непрозрачным id, а не пары дружбы:
-- события DELETE в Realtime не фильтруются RLS так же, как SELECT.
create table if not exists public.friendship_events (
  id uuid primary key default gen_random_uuid(), recipient_id uuid not null, created_at timestamptz not null default now()
);
create index if not exists friendship_events_recipient_created_idx on public.friendship_events(recipient_id,created_at);
alter table public.friendship_events enable row level security;
drop policy if exists friendship_events_read_own on public.friendship_events;
create policy friendship_events_read_own on public.friendship_events for select to authenticated using (recipient_id=auth.uid());
grant select on public.friendship_events to authenticated;
create or replace function public.notify_friendship_change() returns trigger language plpgsql security definer set search_path=public as $$
declare v_low uuid; v_high uuid;
begin
  if TG_OP='DELETE' then v_low:=old.user_low; v_high:=old.user_high;
  else v_low:=new.user_low; v_high:=new.user_high; end if;
  delete from public.friendship_events where recipient_id in (v_low,v_high) and created_at < now()-interval '7 days';
  insert into public.friendship_events(recipient_id) values(v_low),(v_high);
  if TG_OP='DELETE' then return old; end if; return new;
end $$;
revoke all on function public.notify_friendship_change() from public,anon,authenticated;
drop trigger if exists friendship_change_notification on public.friendships;
create trigger friendship_change_notification after insert or update or delete on public.friendships for each row execute function public.notify_friendship_change();
do $$ begin
  if exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='friendships') then alter publication supabase_realtime drop table public.friendships; end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='friendship_events') then alter publication supabase_realtime add table public.friendship_events; end if;
end $$;

-- ===== upgrade_privacy.sql =====
-- Блокировка личного контакта. Общие группы и сообщества не ограничиваются.

create or replace function public.block_user(p_target uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid();
begin
  if v_uid is null or p_target is null or p_target=v_uid or not exists(select 1 from public.profiles where id=p_target) then raise exception 'Пользователь недоступен'; end if;
  perform pg_advisory_xact_lock(hashtextextended(least(v_uid,p_target)::text || greatest(v_uid,p_target)::text,0));
  insert into public.user_blocks(blocker_id,blocked_id) values(v_uid,p_target) on conflict do nothing;
  delete from public.friendships where user_low=least(v_uid,p_target) and user_high=greatest(v_uid,p_target);
  delete from public.friendship_events where recipient_id in (v_uid,p_target) and created_at < now()-interval '7 days';
  insert into public.friendship_events(recipient_id) values(v_uid),(p_target);
end $$;
create or replace function public.unblock_user(p_target uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid();
begin
  if v_uid is null or p_target is null or p_target=v_uid then raise exception 'Пользователь недоступен'; end if;
  perform pg_advisory_xact_lock(hashtextextended(least(v_uid,p_target)::text || greatest(v_uid,p_target)::text,0));
  delete from public.user_blocks where blocker_id=v_uid and blocked_id=p_target;
  if not found then raise exception 'Блокировка не найдена'; end if;
  delete from public.friendship_events where recipient_id in (v_uid,p_target) and created_at < now()-interval '7 days';
  insert into public.friendship_events(recipient_id) values(v_uid),(p_target);
end $$;
create or replace function public.list_my_blocks() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'nickname',p.nickname,'username',p.username,'avatar_path',p.avatar_path,'avatar_color',p.avatar_color) order by b.created_at desc),'[]'::jsonb)
  from public.user_blocks b join public.profiles p on p.id=b.blocked_id where auth.uid() is not null and b.blocker_id=auth.uid();
$$;
-- Доступен только членам комнаты и не раскрывает, кто именно инициировал блокировку.
create or replace function public.direct_contact_allowed(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.rooms r join public.room_members me on me.room_id=r.id and me.user_id=auth.uid()
    where r.id=p_room_id and (r.type<>'direct' or not exists(select 1 from public.room_members other where other.room_id=r.id and other.user_id<>auth.uid() and public.has_block(auth.uid(),other.user_id))));
$$;
create or replace function public.can_send_message(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.rooms r join public.room_members m on m.room_id=r.id where r.id=p_room_id and m.user_id=auth.uid()
    and (r.type <> 'direct' or public.direct_contact_allowed(r.id))
    and (r.type <> 'channel' or r.created_by=auth.uid() or m.role='admin' or exists(select 1 from public.community_channels cc join public.community_members cm on cm.community_id=cc.community_id where cc.room_id=r.id and cm.user_id=auth.uid())));
$$;
revoke all on function public.block_user(uuid),public.unblock_user(uuid),public.list_my_blocks(),public.direct_contact_allowed(uuid) from public,anon;
grant execute on function public.block_user(uuid),public.unblock_user(uuid),public.list_my_blocks(),public.direct_contact_allowed(uuid) to authenticated;
-- Сохраняем все существующие ограничения групповых и голосовых вызовов.
drop policy if exists call_signals_send on public.call_signals;
create policy call_signals_send on public.call_signals for insert to authenticated with check (
 sender_id=auth.uid() and recipient_id<>auth.uid() and public.is_room_member(room_id)
 and exists(select 1 from public.room_members m where m.room_id=call_signals.room_id and m.user_id=recipient_id)
 and exists(select 1 from public.rooms r where r.id=call_signals.room_id and (
   (r.type='direct' and public.direct_contact_allowed(r.id) and call_signals.kind in ('offer','answer','ice','hangup','decline')) or
   (r.type='group' and not public.is_community_voice(r.id) and call_signals.kind in ('group_invite','group_join','group_presence','group_offer','group_answer','group_ice','group_leave','group_decline') and (select count(*) from public.room_members gm where gm.room_id=r.id) between 2 and 4)
   or (r.type='group' and call_signals.kind in ('group_join','group_presence','group_offer','group_answer','group_ice','group_leave') and public.voice_signal_allowed(r.id,recipient_id))
 )) and pg_column_size(payload)<65536
);

-- ===== upgrade_community_profile.sql =====
-- Дополнительные поля профиля сообщества и атомарное сохранение.

alter table public.communities add column if not exists banner_color text not null default '#59233c';
alter table public.communities add column if not exists traits text[] not null default array[]::text[];
create or replace function public.valid_community_traits(p_traits text[]) returns boolean language sql immutable set search_path=public as $$
 select p_traits is not null and cardinality(p_traits)<=5 and array_position(p_traits,null) is null
   and not exists(select 1 from unnest(p_traits) t where char_length(trim(t)) not between 1 and 30);
$$;
alter table public.communities drop constraint if exists communities_banner_color_format;
alter table public.communities add constraint communities_banner_color_format check (banner_color ~ '^#[0-9a-fA-F]{6}$');
alter table public.communities drop constraint if exists communities_traits_valid;
alter table public.communities add constraint communities_traits_valid check (public.valid_community_traits(traits));
create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'traits',c.traits,
    'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
    'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
  from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.update_community_profile(p_community_id uuid,p_name text,p_description text,p_avatar_path text,p_banner_color text,p_traits text[]) returns void language plpgsql security definer set search_path=public as $$
declare v_traits text[];
begin
  if p_banner_color is null or p_banner_color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Неверный цвет баннера'; end if;
  if not public.valid_community_traits(p_traits) then raise exception 'Допускается до пяти особенностей длиной до 30 символов'; end if;
  select coalesce(array_agg(trim(t) order by ord),array[]::text[]) into v_traits from unnest(p_traits) with ordinality as a(t,ord);
  perform public.update_community_settings(p_community_id,p_name,p_description,p_avatar_path);
  update public.communities set banner_color=p_banner_color,traits=v_traits where id=p_community_id and owner_id=auth.uid();
  if not found then raise exception 'Изменять сообщество может только владелец'; end if;
end $$;
revoke all on function public.update_community_profile(uuid,text,text,text,text,text[]) from public,anon;
grant execute on function public.update_community_profile(uuid,text,text,text,text,text[]) to authenticated;

-- ===== upgrade_custom_banners.sql =====
-- Кастомные баннеры профилей и сообществ. Изображения доступны авторизованным пользователям.

alter table public.profiles add column if not exists banner_path text;
alter table public.communities add column if not exists banner_path text;
alter table public.profiles drop constraint if exists profiles_banner_path_check;
alter table public.profiles add constraint profiles_banner_path_check check (banner_path is null or banner_path ~ ('^' || id::text || '/[0-9a-f-]+$'));
alter table public.communities drop constraint if exists communities_banner_path_check;
alter table public.communities add constraint communities_banner_path_check check (banner_path is null or banner_path ~ ('^' || owner_id::text || '/[0-9a-f-]+$'));
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('profile-banners','profile-banners',false,5242880,array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do update set public=false,file_size_limit=5242880,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists banners_read on storage.objects;
create policy banners_read on storage.objects for select to authenticated using(bucket_id='profile-banners');
drop policy if exists banners_insert on storage.objects;
create policy banners_insert on storage.objects for insert to authenticated with check (
 bucket_id='profile-banners' and split_part(name,'/',1)=auth.uid()::text
 and split_part(name,'/',2) ~ '^[0-9a-f-]+$' and split_part(name,'/',3)=''
);
-- Не удаляем файлы из Storage автоматически: старый путь может использоваться другим профилем сообщества.
create or replace function public.validate_profile_banner() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.banner_path is not null and not exists(select 1 from storage.objects where bucket_id='profile-banners' and name=new.banner_path) then raise exception 'Файл баннера не найден'; end if;
 return new;
end $$;
drop trigger if exists profile_banner_check on public.profiles;
create trigger profile_banner_check before insert or update of banner_path on public.profiles for each row execute function public.validate_profile_banner();
revoke all on function public.validate_profile_banner() from public,anon,authenticated;
create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.update_community_profile_with_banner(p_community_id uuid,p_name text,p_description text,p_avatar_path text,p_banner_color text,p_traits text[],p_banner_path text) returns void language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
 if p_banner_path is not null and (p_banner_path !~ ('^' || auth.uid()::text || '/[0-9a-f-]+$') or not exists(select 1 from storage.objects where bucket_id='profile-banners' and name=p_banner_path)) then raise exception 'Файл баннера не найден'; end if;
 perform public.update_community_profile(p_community_id,p_name,p_description,p_avatar_path,p_banner_color,p_traits);
 update public.communities set banner_path=p_banner_path where id=p_community_id and owner_id=auth.uid();
 if not found then raise exception 'Изменять сообщество может только владелец'; end if;
end $$;
revoke all on function public.update_community_profile_with_banner(uuid,text,text,text,text,text[],text) from public,anon;
grant execute on function public.update_community_profile_with_banner(uuid,text,text,text,text,text[],text) to authenticated;

-- ===== upgrade_profile_details.sql =====
-- Необязательные публичные поля карточки профиля.

alter table public.profiles add column if not exists status_text text not null default '';
alter table public.profiles add column if not exists pronouns text not null default '';
alter table public.profiles drop constraint if exists profiles_status_text_length;
alter table public.profiles add constraint profiles_status_text_length check (char_length(status_text)<=80);
alter table public.profiles drop constraint if exists profiles_pronouns_length;
alter table public.profiles add constraint profiles_pronouns_length check (char_length(pronouns)<=40);

-- ===== upgrade_community_leave.sql =====
-- Участник может покинуть сообщество; сообщения при этом сохраняются.

create or replace function public.leave_community(p_community_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid(); v_owner uuid;
begin
 if v_uid is null then raise exception 'Требуется авторизация'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=v_uid) then raise exception 'Сообщество недоступно'; end if;
 if v_owner=v_uid then raise exception 'Владелец не может покинуть своё сообщество'; end if;
 delete from public.voice_sessions where user_id=v_uid and room_id in (select room_id from public.community_voice_channels where community_id=p_community_id);
 delete from public.room_members where user_id=v_uid and room_id in (select room_id from public.community_channels where community_id=p_community_id union select room_id from public.community_voice_channels where community_id=p_community_id);
 delete from public.community_members where community_id=p_community_id and user_id=v_uid;
end $$;
revoke all on function public.leave_community(uuid) from public,anon;
grant execute on function public.leave_community(uuid) to authenticated;

-- ===== upgrade_community_moderation.sql =====
-- Баны и журнал действий модерации. Существующие данные не удаляются.

create table if not exists public.community_bans (
 community_id uuid not null references public.communities(id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 actor_id uuid references public.profiles(id) on delete set null,
 reason text not null default '' check (char_length(reason)<=200),
 created_at timestamptz not null default now(),
 primary key(community_id,user_id)
);
create table if not exists public.community_moderation_log (
 id bigint generated always as identity primary key,
 community_id uuid not null references public.communities(id) on delete cascade,
 actor_id uuid references public.profiles(id) on delete set null,
 target_id uuid references public.profiles(id) on delete set null,
 action text not null check(action in ('ban','unban')),
 reason text not null default '', created_at timestamptz not null default now()
);
alter table public.community_bans enable row level security;
alter table public.community_moderation_log enable row level security;
revoke all on public.community_bans, public.community_moderation_log from public,anon,authenticated;
-- Проверка работает для всех способов вступления, включая старые приглашения и прямое добавление.
create or replace function public.check_community_ban() returns trigger language plpgsql security definer set search_path=public as $$
begin
 perform 1 from public.communities where id=new.community_id for update;
 if exists(select 1 from public.community_bans where community_id=new.community_id and user_id=new.user_id) then raise exception 'Доступ к сообществу запрещён'; end if;
 return new;
end $$;
drop trigger if exists community_ban_check on public.community_members;
create trigger community_ban_check before insert on public.community_members for each row execute function public.check_community_ban();
create or replace function public.moderate_community_ban(p_community_id uuid,p_user_id uuid,p_ban boolean,p_reason text default '') returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_actor_role text; v_target_role text; v_reason text:=trim(coalesce(p_reason,''));
begin
 if auth.uid() is null or p_user_id is null or p_ban is null or char_length(v_reason)>200 then raise exception 'Неверные параметры'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 select role into v_actor_role from public.community_members where community_id=p_community_id and user_id=auth.uid();
 if v_owner is null or v_actor_role is null or (v_owner<>auth.uid() and v_actor_role<>'admin') then raise exception 'Недостаточно прав'; end if;
 if p_user_id=v_owner or p_user_id=auth.uid() then raise exception 'Нельзя заблокировать этого участника'; end if;
 if p_ban then
  select role into v_target_role from public.community_members where community_id=p_community_id and user_id=p_user_id;
  if v_target_role is null or (v_owner<>auth.uid() and v_target_role='admin') then raise exception 'Нельзя заблокировать этого участника'; end if;
  insert into public.community_bans(community_id,user_id,actor_id,reason) values(p_community_id,p_user_id,auth.uid(),v_reason);
  perform public.remove_community_member(p_community_id,p_user_id);
 else
  delete from public.community_bans where community_id=p_community_id and user_id=p_user_id;
  if not found then raise exception 'Блокировка не найдена'; end if;
 end if;
 insert into public.community_moderation_log(community_id,actor_id,target_id,action,reason) values(p_community_id,auth.uid(),p_user_id,case when p_ban then 'ban' else 'unban' end,case when p_ban then v_reason else '' end);
end $$;
create or replace function public.list_community_moderation(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=auth.uid() and (m.role='admin' or c.owner_id=auth.uid())) then raise exception 'Недостаточно прав'; end if;
 return jsonb_build_object('bans',coalesce((select jsonb_agg(jsonb_build_object('id',b.user_id,'name',p.nickname,'reason',b.reason,'created_at',b.created_at) order by b.created_at desc) from public.community_bans b join public.profiles p on p.id=b.user_id where b.community_id=p_community_id),'[]'::jsonb), 'log',coalesce((select jsonb_agg(row_to_json(x) order by x.created_at desc,x.id desc) from (select l.id,l.action,l.reason,l.created_at,coalesce(a.nickname,'Удалённый пользователь') actor,coalesce(t.nickname,'Удалённый пользователь') target from public.community_moderation_log l left join public.profiles a on a.id=l.actor_id left join public.profiles t on t.id=l.target_id where l.community_id=p_community_id order by l.created_at desc,l.id desc limit 100) x),'[]'::jsonb));
end $$;
revoke all on function public.check_community_ban(),public.moderate_community_ban(uuid,uuid,boolean,text),public.list_community_moderation(uuid) from public,anon,authenticated;
grant execute on function public.moderate_community_ban(uuid,uuid,boolean,text),public.list_community_moderation(uuid) to authenticated;

-- ===== upgrade_community_custom_roles.sql =====
-- Пользовательские роли-метки. Права участников не изменяются.

create table if not exists public.community_custom_roles (
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id) on delete cascade,
 name text not null check (char_length(trim(name)) between 1 and 32),
 color text not null check (color ~ '^#[0-9a-fA-F]{6}$'),
 created_at timestamptz not null default now(),
 unique(community_id,id)
);
create unique index if not exists community_custom_roles_name_unique on public.community_custom_roles (community_id,lower(name));
create table if not exists public.community_role_assignments (
 community_id uuid not null,
 role_id uuid not null,
 user_id uuid not null,
 primary key(role_id,user_id),
 foreign key(community_id,role_id) references public.community_custom_roles(community_id,id) on delete cascade,
 foreign key(community_id,user_id) references public.community_members(community_id,user_id) on delete cascade
);
alter table public.community_custom_roles enable row level security;
alter table public.community_role_assignments enable row level security;
revoke all on public.community_custom_roles,public.community_role_assignments from public,anon,authenticated;
create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;
create or replace function public.create_community_custom_role(p_community_id uuid,p_name text,p_color text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_id uuid; v_name text:=trim(p_name);
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Управлять ролями может только владелец'; end if;
 if v_name is null or char_length(v_name) not between 1 and 32 or p_color is null or p_color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Проверьте название и цвет роли'; end if;
 if (select count(*) from public.community_custom_roles where community_id=p_community_id)>=25 then raise exception 'Не более 25 пользовательских ролей'; end if;
 insert into public.community_custom_roles(community_id,name,color) values(p_community_id,v_name,lower(p_color)) returning id into v_id; return v_id;
end $$;
create or replace function public.delete_community_custom_role(p_community_id uuid,p_role_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Управлять ролями может только владелец'; end if;
 delete from public.community_custom_roles where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
create or replace function public.set_community_custom_role(p_community_id uuid,p_role_id uuid,p_user_id uuid,p_assigned boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Управлять ролями может только владелец'; end if;
 if p_assigned is null or not exists(select 1 from public.community_custom_roles where community_id=p_community_id and id=p_role_id) or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=p_user_id) then raise exception 'Роль или участник не найдены'; end if;
 if p_assigned then
  if (select count(*) from public.community_role_assignments where community_id=p_community_id and user_id=p_user_id)>=10 and not exists(select 1 from public.community_role_assignments where role_id=p_role_id and user_id=p_user_id) then raise exception 'Не более 10 ролей на участника'; end if;
  insert into public.community_role_assignments(community_id,role_id,user_id) values(p_community_id,p_role_id,p_user_id) on conflict do nothing;
 else delete from public.community_role_assignments where community_id=p_community_id and role_id=p_role_id and user_id=p_user_id; end if;
end $$;
revoke all on function public.list_community_custom_roles(uuid),public.create_community_custom_role(uuid,text,text),public.delete_community_custom_role(uuid,uuid),public.set_community_custom_role(uuid,uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.list_community_custom_roles(uuid),public.create_community_custom_role(uuid,text,text),public.delete_community_custom_role(uuid,uuid),public.set_community_custom_role(uuid,uuid,uuid,boolean) to authenticated;

-- ===== upgrade_community_audit.sql =====
-- Расширение журнала: только новые действия, старые записи остаются без изменений.

alter table public.community_moderation_log drop constraint if exists community_moderation_log_action_check;
alter table public.community_moderation_log add constraint community_moderation_log_action_check check(action in (
 'ban','unban','member_join','member_leave','admin_grant','admin_revoke',
 'role_create','role_delete','role_edit','role_permissions','role_assign','role_unassign','text_create','text_delete','text_edit','voice_create','voice_delete','voice_edit','invite_create','invite_revoke','settings_update','category_create','category_edit','category_delete','category_move','pin_add','pin_remove','message_delete','timeout_set','timeout_remove'
));
create index if not exists community_moderation_log_recent_idx on public.community_moderation_log(community_id,created_at desc,id desc);
-- События фиксируются в той же транзакции, что и исходная операция. Исторические действия не восстанавливаются.
create or replace function public.audit_community_events() returns trigger language plpgsql security definer set search_path=public as $$
declare v_community uuid; v_target uuid; v_actor uuid:=auth.uid(); v_action text; v_detail text:=''; v_role_name text;
begin
 if tg_table_name='communities' then
  if new is not distinct from old then return new; end if;
  v_community:=new.id; v_action:='settings_update';
 elsif tg_table_name='community_members' then
  if tg_op='INSERT' then v_community:=new.community_id;v_target:=new.user_id;v_action:='member_join';
  elsif tg_op='DELETE' then v_community:=old.community_id;v_target:=old.user_id;v_action:='member_leave';
  else
   if new.role is not distinct from old.role then return new; end if;
   v_community:=new.community_id;v_target:=new.user_id;v_action:=case when new.role='admin' then 'admin_grant' else 'admin_revoke' end;
  end if;
 elsif tg_table_name='community_custom_roles' then
  if tg_op='INSERT' then v_community:=new.community_id;v_action:='role_create';v_detail:=new.name;
  elsif tg_op='DELETE' then v_community:=old.community_id;v_action:='role_delete';v_detail:=old.name;
  else
   if (to_jsonb(new)->'can_moderate') is distinct from (to_jsonb(old)->'can_moderate') then
    v_community:=new.community_id;v_action:='role_permissions';v_detail:=new.name || case when (to_jsonb(new)->>'can_moderate')::boolean then ' — модерация включена' else ' — модерация отключена' end;
   elsif (to_jsonb(new)->'can_manage_messages') is distinct from (to_jsonb(old)->'can_manage_messages') then
    v_community:=new.community_id;v_action:='role_permissions';v_detail:=new.name || case when (to_jsonb(new)->>'can_manage_messages')::boolean then ' — управление сообщениями включено' else ' — управление сообщениями отключено' end;
   elsif (to_jsonb(new)->'can_manage_invites') is distinct from (to_jsonb(old)->'can_manage_invites') then
    v_community:=new.community_id;v_action:='role_permissions';v_detail:=new.name || case when (to_jsonb(new)->>'can_manage_invites')::boolean then ' — управление приглашениями включено' else ' — управление приглашениями отключено' end;
   elsif (to_jsonb(new)->'can_manage_channels') is distinct from (to_jsonb(old)->'can_manage_channels') then
    v_community:=new.community_id;v_action:='role_permissions';v_detail:=new.name || case when (to_jsonb(new)->>'can_manage_channels')::boolean then ' — управление каналами включено' else ' — управление каналами отключено' end;
   elsif new.name is distinct from old.name or new.color is distinct from old.color then
    v_community:=new.community_id;v_action:='role_edit';v_detail:=new.name;
   else return null; end if;
  end if;
 elsif tg_table_name='community_role_assignments' then
  if tg_op='INSERT' then v_community:=new.community_id;v_target:=new.user_id;v_action:='role_assign';select name into v_role_name from public.community_custom_roles where id=new.role_id and community_id=new.community_id;
  else v_community:=old.community_id;v_target:=old.user_id;v_action:='role_unassign';select name into v_role_name from public.community_custom_roles where id=old.role_id and community_id=old.community_id; end if;
  -- Каскадное удаление участника или самой роли уже отражено отдельным событием.
  if v_role_name is null or not exists(select 1 from public.community_members where community_id=v_community and user_id=v_target) then return null; end if;
  v_detail:=v_role_name;
 elsif tg_table_name='community_channels' then
  v_community:=new.community_id;v_action:='text_create';select coalesce(name,'') into v_detail from public.rooms where id=new.room_id;
 elsif tg_table_name='community_voice_channels' then
  v_community:=new.community_id;v_action:='voice_create';select coalesce(name,'') into v_detail from public.rooms where id=new.room_id;
 elsif tg_table_name='rooms' then
  select community_id into v_community from public.community_channels where room_id=old.id;
  if v_community is not null then v_action:='text_delete';else select community_id into v_community from public.community_voice_channels where room_id=old.id;if v_community is not null then v_action:='voice_delete';end if;end if;
  v_detail:=coalesce(old.name,'');
 end if;
 -- При каскадном удалении сообщества нет места для хранения его журнала.
 if v_community is null or not exists(select 1 from public.communities where id=v_community) then if tg_when='BEFORE' then return old; else return null; end if; end if;
 if v_actor is not null and not exists(select 1 from public.profiles where id=v_actor) then v_actor:=null;end if;
 if v_target is not null and not exists(select 1 from public.profiles where id=v_target) then v_target:=null;end if;
 insert into public.community_moderation_log(community_id,actor_id,target_id,action,reason) values(v_community,v_actor,v_target,v_action,coalesce(v_detail,''));
 if tg_when='BEFORE' then return old; end if;
 return null;
end $$;
revoke all on function public.audit_community_events() from public,anon,authenticated;
drop trigger if exists audit_community_settings on public.communities;
create trigger audit_community_settings after update on public.communities for each row execute function public.audit_community_events();
drop trigger if exists audit_community_members on public.community_members;
create trigger audit_community_members after insert or update or delete on public.community_members for each row execute function public.audit_community_events();
drop trigger if exists audit_community_roles on public.community_custom_roles;
create trigger audit_community_roles after insert or update or delete on public.community_custom_roles for each row execute function public.audit_community_events();
drop trigger if exists audit_community_assignments on public.community_role_assignments;
create trigger audit_community_assignments after insert or delete on public.community_role_assignments for each row execute function public.audit_community_events();
drop trigger if exists audit_community_text_create on public.community_channels;
create trigger audit_community_text_create after insert on public.community_channels for each row execute function public.audit_community_events();
drop trigger if exists audit_community_voice_create on public.community_voice_channels;
create trigger audit_community_voice_create after insert on public.community_voice_channels for each row execute function public.audit_community_events();
drop trigger if exists audit_community_room_delete on public.rooms;
create trigger audit_community_room_delete before delete on public.rooms for each row execute function public.audit_community_events();

-- ===== upgrade_community_role_permissions.sql =====
-- Первая настраиваемая привилегия ролей. По умолчанию новые и старые роли без прав.

alter table public.community_custom_roles add column if not exists can_moderate boolean not null default false;
create or replace function public.community_custom_moderator(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_role_assignments a join public.community_custom_roles r on r.community_id=a.community_id and r.id=a.role_id join public.community_members m on m.community_id=a.community_id and m.user_id=a.user_id where a.community_id=p_community_id and a.user_id=p_user_id and r.can_moderate);
$$;
revoke all on function public.community_custom_moderator(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_custom_role_moderation(p_community_id uuid,p_role_id uuid,p_enabled boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() or p_enabled is null then raise exception 'Управлять правами ролей может только владелец'; end if;
 update public.community_custom_roles set can_moderate=p_enabled where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
revoke all on function public.set_custom_role_moderation(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_custom_role_moderation(uuid,uuid,boolean) to authenticated;
create or replace function public.update_community_custom_role(p_community_id uuid,p_role_id uuid,p_name text,p_color text) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text:=trim(p_name);
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Изменять роли может только владелец'; end if;
 if v_name is null or char_length(v_name) not between 1 and 32 or p_color is null or p_color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Проверьте название и цвет роли'; end if;
 update public.community_custom_roles set name=v_name,color=lower(p_color) where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
revoke all on function public.update_community_custom_role(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.update_community_custom_role(uuid,uuid,text,text) to authenticated;
create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color,'can_moderate',r.can_moderate) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;
create or replace function public.list_community_members(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',m.user_id,'role',m.role,'name',p.nickname,'username',p.username,'avatar_path',p.avatar_path,'avatar_color',p.avatar_color,'can_moderate',public.community_custom_moderator(p_community_id,m.user_id)) order by p.nickname) from public.community_members m join public.profiles p on p.id=m.user_id where m.community_id=p_community_id),'[]'::jsonb);
end $$;

create or replace function public.remove_community_member(p_community_id uuid,p_user_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_actor text; v_target text;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null then raise exception 'Сообщество недоступно'; end if;
  select role into v_actor from public.community_members where community_id=p_community_id and user_id=auth.uid();
  select role into v_target from public.community_members where community_id=p_community_id and user_id=p_user_id;
  if v_actor is null or (v_owner<>auth.uid() and v_actor<>'admin' and not public.community_custom_moderator(p_community_id,auth.uid())) then raise exception 'Недостаточно прав'; end if;
  if v_target is null or p_user_id=v_owner or p_user_id=auth.uid() or (v_owner<>auth.uid() and (v_target='admin' or public.community_custom_moderator(p_community_id,p_user_id))) then raise exception 'Нельзя удалить этого участника'; end if;
  delete from public.voice_sessions where user_id=p_user_id and room_id in (select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.room_members where user_id=p_user_id and room_id in (select room_id from public.community_channels where community_id=p_community_id union select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.community_members where community_id=p_community_id and user_id=p_user_id;
end $$;

create or replace function public.moderate_community_ban(p_community_id uuid,p_user_id uuid,p_ban boolean,p_reason text default '') returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_actor_role text; v_target_role text; v_reason text:=trim(coalesce(p_reason,''));
begin
 if auth.uid() is null or p_user_id is null or p_ban is null or char_length(v_reason)>200 then raise exception 'Неверные параметры'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 select role into v_actor_role from public.community_members where community_id=p_community_id and user_id=auth.uid();
 if v_owner is null or v_actor_role is null or (v_owner<>auth.uid() and v_actor_role<>'admin' and not public.community_custom_moderator(p_community_id,auth.uid())) then raise exception 'Недостаточно прав'; end if;
 if p_user_id=v_owner or p_user_id=auth.uid() then raise exception 'Нельзя заблокировать этого участника'; end if;
 if p_ban then
  select role into v_target_role from public.community_members where community_id=p_community_id and user_id=p_user_id;
  if v_target_role is null or (v_owner<>auth.uid() and (v_target_role='admin' or public.community_custom_moderator(p_community_id,p_user_id))) then raise exception 'Нельзя заблокировать этого участника'; end if;
  insert into public.community_bans(community_id,user_id,actor_id,reason) values(p_community_id,p_user_id,auth.uid(),v_reason);
  perform public.remove_community_member(p_community_id,p_user_id);
 else
  delete from public.community_bans where community_id=p_community_id and user_id=p_user_id;
  if not found then raise exception 'Блокировка не найдена'; end if;
 end if;
 insert into public.community_moderation_log(community_id,actor_id,target_id,action,reason) values(p_community_id,auth.uid(),p_user_id,case when p_ban then 'ban' else 'unban' end,case when p_ban then v_reason else '' end);
end $$;
create or replace function public.list_community_moderation(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=auth.uid() and (m.role='admin' or c.owner_id=auth.uid() or public.community_custom_moderator(p_community_id,auth.uid()))) then raise exception 'Недостаточно прав'; end if;
 return jsonb_build_object('bans',coalesce((select jsonb_agg(jsonb_build_object('id',b.user_id,'name',p.nickname,'reason',b.reason,'created_at',b.created_at) order by b.created_at desc) from public.community_bans b join public.profiles p on p.id=b.user_id where b.community_id=p_community_id),'[]'::jsonb), 'log',coalesce((select jsonb_agg(row_to_json(x) order by x.created_at desc,x.id desc) from (select l.id,l.action,l.reason,l.created_at,coalesce(a.nickname,'Удалённый пользователь') actor,coalesce(t.nickname,'Удалённый пользователь') target from public.community_moderation_log l left join public.profiles a on a.id=l.actor_id left join public.profiles t on t.id=l.target_id where l.community_id=p_community_id order by l.created_at desc,l.id desc limit 100) x),'[]'::jsonb));
end $$;
revoke all on function public.list_community_custom_roles(uuid),public.list_community_members(uuid),public.remove_community_member(uuid,uuid),public.moderate_community_ban(uuid,uuid,boolean,text),public.list_community_moderation(uuid) from public,anon;
grant execute on function public.list_community_custom_roles(uuid),public.list_community_members(uuid),public.remove_community_member(uuid,uuid),public.moderate_community_ban(uuid,uuid,boolean,text),public.list_community_moderation(uuid) to authenticated;

-- ===== upgrade_community_channel_details.sql =====
-- Названия и темы текстовых каналов сообществ; существующие сообщения сохраняются.

alter table public.community_channels add column if not exists topic text not null default '';
alter table public.community_channels drop constraint if exists community_channels_topic_length;
alter table public.community_channels add constraint community_channels_topic_length check (char_length(topic)<=200);
create or replace function public.list_community_channel_details(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',room_id,'topic',topic) order by created_at,room_id) from public.community_channels where community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.update_community_channel_details(p_community_id uuid,p_room_id uuid,p_name text,p_topic text) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old_name text;v_old_topic text;v_name text:=trim(p_name);v_topic text:=trim(p_topic);
begin
 if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
 if v_topic is null or char_length(v_topic)>200 then raise exception 'Тема должна содержать не более 200 символов'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is distinct from auth.uid() then raise exception 'Изменять канал может только владелец сообщества'; end if;
 select r.name,cc.topic into v_old_name,v_old_topic from public.community_channels cc join public.rooms r on r.id=cc.room_id where cc.community_id=p_community_id and cc.room_id=p_room_id for update of cc,r;
 if not found then raise exception 'Текстовый канал не найден в этом сообществе'; end if;
 if v_old_name is distinct from v_name or v_old_topic is distinct from v_topic then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_channels set topic=v_topic where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'text_edit',v_name);
 end if;
end $$;
revoke all on function public.list_community_channel_details(uuid),public.update_community_channel_details(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.list_community_channel_details(uuid),public.update_community_channel_details(uuid,uuid,text,text) to authenticated;

-- ===== upgrade_community_voice_settings.sql =====
-- Настройки голосовых каналов. Существующий лимит по умолчанию остаётся равным 4.

alter table public.community_voice_channels add column if not exists user_limit integer not null default 4;
alter table public.community_voice_channels drop constraint if exists community_voice_channels_user_limit_check;
alter table public.community_voice_channels add constraint community_voice_channels_user_limit_check check (user_limit between 1 and 4);
create or replace function public.list_community_voice_details(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',room_id,'user_limit',user_limit) order by created_at,room_id) from public.community_voice_channels where community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.update_community_voice_settings(p_community_id uuid,p_room_id uuid,p_name text,p_user_limit integer) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text:=trim(p_name);v_old_name text;v_old_limit integer;v_active integer;
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if p_user_limit is null or p_user_limit not between 1 and 4 then raise exception 'Лимит должен быть от 1 до 4 участников';end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is distinct from auth.uid() then raise exception 'Изменять канал может только владелец сообщества';end if;
 select r.name,vc.user_limit into v_old_name,v_old_limit from public.community_voice_channels vc join public.rooms r on r.id=vc.room_id where vc.community_id=p_community_id and vc.room_id=p_room_id for update of vc,r;
 if not found then raise exception 'Голосовой канал не найден в этом сообществе';end if;
 select count(*) into v_active from public.voice_sessions where room_id=p_room_id and expires_at>now();
 if p_user_limit<v_active then raise exception 'Сейчас в канале % участников. Сначала дождитесь, пока кто-то выйдет',v_active;end if;
 if v_old_name is distinct from v_name or v_old_limit is distinct from p_user_limit then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_voice_channels set user_limit=p_user_limit where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'voice_edit',v_name || ' — лимит ' || p_user_limit::text);
 end if;
end $$;
-- Та же блокировка строки используется для входа и изменения лимита.
create or replace function public.join_voice_channel(p_room_id uuid,p_session_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare v_limit integer;
begin
 if auth.uid() is null or p_session_id is null then raise exception 'Требуется авторизация';end if;
 select user_limit into v_limit from public.community_voice_channels where room_id=p_room_id for update;
 if not found or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Нет доступа к голосовому каналу';end if;
 delete from public.voice_sessions where room_id=p_room_id and expires_at<=now();
 if exists(select 1 from public.voice_sessions where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Вы уже вошли в этот канал на другом устройстве';end if;
 if (select count(*) from public.voice_sessions where room_id=p_room_id)>=v_limit then raise exception 'Голосовой канал заполнен (лимит: %)',v_limit;end if;
 insert into public.voice_sessions values(p_room_id,auth.uid(),p_session_id,now()+interval '90 seconds');
 return public.voice_channel_roster(p_room_id);
end $$;
revoke all on function public.list_community_voice_details(uuid),public.update_community_voice_settings(uuid,uuid,text,integer),public.join_voice_channel(uuid,uuid) from public,anon,authenticated;
grant execute on function public.list_community_voice_details(uuid),public.update_community_voice_settings(uuid,uuid,text,integer),public.join_voice_channel(uuid,uuid) to authenticated;

-- ===== upgrade_community_invite_management.sql =====
-- Отзыв активного приглашения без создания новой ссылки.

create or replace function public.create_community_invite(p_community_id uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_token uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Создавать приглашения может только владелец';end if;
 delete from public.community_invites where community_id=p_community_id;
 insert into public.community_invites(community_id,expires_at) values(p_community_id,now()+interval '7 days') returning token into v_token;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_create','');
 return v_token;
end $$;
create or replace function public.revoke_community_invites(p_community_id uuid) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_revoked integer;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Отзывать приглашения может только владелец';end if;
 delete from public.community_invites where community_id=p_community_id;
 get diagnostics v_revoked=row_count;
 if v_revoked>0 then insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_revoke','');end if;
 return v_revoked>0;
end $$;
revoke all on function public.create_community_invite(uuid),public.revoke_community_invites(uuid) from public,anon,authenticated;
grant execute on function public.create_community_invite(uuid),public.revoke_community_invites(uuid) to authenticated;

-- ===== upgrade_community_channel_permissions.sql =====
-- Отдельное право управлять каналами; роли по умолчанию не получают его автоматически.

alter table public.community_custom_roles add column if not exists can_manage_channels boolean not null default false;
create or replace function public.community_channel_manager(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=p_user_id and (c.owner_id=p_user_id or exists(select 1 from public.community_role_assignments a join public.community_custom_roles r on r.community_id=a.community_id and r.id=a.role_id where a.community_id=m.community_id and a.user_id=m.user_id and r.can_manage_channels)));
$$;
revoke all on function public.community_channel_manager(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_custom_role_channel_management(p_community_id uuid,p_role_id uuid,p_enabled boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() or p_enabled is null then raise exception 'Управлять правами ролей может только владелец'; end if;
 update public.community_custom_roles set can_manage_channels=p_enabled where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
revoke all on function public.set_custom_role_channel_management(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_custom_role_channel_management(uuid,uuid,boolean) to authenticated;

create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color,'can_moderate',r.can_moderate,'can_manage_channels',r.can_manage_channels) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;

create or replace function public.create_community_channel(p_community_id uuid,p_name text) returns uuid
language plpgsql security definer set search_path=public as $$
declare v_room uuid; v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  if (select count(*) from public.community_channels where community_id=p_community_id) >= 50 then raise exception 'Не более 50 каналов в сообществе'; end if;
  insert into public.rooms(name,type,created_by) values(trim(p_name),'channel',v_owner) returning id into v_room;
  insert into public.community_channels(community_id,room_id) values(p_community_id,v_room);
  insert into public.room_members(room_id,user_id) select v_room,user_id from public.community_members where community_id=p_community_id;
  return v_room;
end $$;

create or replace function public.create_community_voice(p_community_id uuid,p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_room uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  if (select count(*) from public.community_voice_channels where community_id=p_community_id)>=20 then raise exception 'Не более 20 голосовых каналов'; end if;
  insert into public.rooms(name,type,created_by) values(trim(p_name),'group',v_owner) returning id into v_room;
  insert into public.community_voice_channels(community_id,room_id) values(p_community_id,v_room);
  insert into public.room_members(room_id,user_id) select v_room,user_id from public.community_members where community_id=p_community_id;
  return v_room;
end $$;

create or replace function public.delete_community_channel(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_community uuid; v_owner uuid;
begin
  select cc.community_id into v_community from public.community_channels cc where cc.room_id=p_room_id;
  if v_community is null then raise exception 'Канал не найден'; end if;
  select owner_id into v_owner from public.communities where id=v_community for update;
  if auth.uid() is null or v_owner is null or not public.community_channel_manager(v_community,auth.uid()) then raise exception 'Нет права управлять каналами'; end if;
  delete from public.rooms where id=p_room_id and exists(select 1 from public.community_channels where community_id=v_community and room_id=p_room_id);
  if not found then raise exception 'Канал не найден'; end if;
end $$;

create or replace function public.delete_community_voice(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_owner uuid;
begin
  select community_id into v_id from public.community_voice_channels where room_id=p_room_id;
  select owner_id into v_owner from public.communities where id=v_id for update;
  if auth.uid() is null or v_owner is null or not public.community_channel_manager(v_id,auth.uid()) then raise exception 'Нет права управлять каналами'; end if;
  delete from public.rooms where id=p_room_id and exists(select 1 from public.community_voice_channels where room_id=p_room_id and community_id=v_id);
  if not found then raise exception 'Канал не найден'; end if;
end $$;

create or replace function public.update_community_channel_details(p_community_id uuid,p_room_id uuid,p_name text,p_topic text) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old_name text;v_old_topic text;v_name text:=trim(p_name);v_topic text:=trim(p_topic);
begin
 if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
 if v_topic is null or char_length(v_topic)>200 then raise exception 'Тема должна содержать не более 200 символов'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами'; end if;
 select r.name,cc.topic into v_old_name,v_old_topic from public.community_channels cc join public.rooms r on r.id=cc.room_id where cc.community_id=p_community_id and cc.room_id=p_room_id for update of cc,r;
 if not found then raise exception 'Текстовый канал не найден в этом сообществе'; end if;
 if v_old_name is distinct from v_name or v_old_topic is distinct from v_topic then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_channels set topic=v_topic where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'text_edit',v_name);
 end if;
end $$;

create or replace function public.update_community_voice_settings(p_community_id uuid,p_room_id uuid,p_name text,p_user_limit integer) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text:=trim(p_name);v_old_name text;v_old_limit integer;v_active integer;
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if p_user_limit is null or p_user_limit not between 1 and 4 then raise exception 'Лимит должен быть от 1 до 4 участников';end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 select r.name,vc.user_limit into v_old_name,v_old_limit from public.community_voice_channels vc join public.rooms r on r.id=vc.room_id where vc.community_id=p_community_id and vc.room_id=p_room_id for update of vc,r;
 if not found then raise exception 'Голосовой канал не найден в этом сообществе';end if;
 select count(*) into v_active from public.voice_sessions where room_id=p_room_id and expires_at>now();
 if p_user_limit<v_active then raise exception 'Сейчас в канале % участников. Сначала дождитесь, пока кто-то выйдет',v_active;end if;
 if v_old_name is distinct from v_name or v_old_limit is distinct from p_user_limit then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_voice_channels set user_limit=p_user_limit where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'voice_edit',v_name || ' — лимит ' || p_user_limit::text);
 end if;
end $$;

revoke all on function public.list_community_custom_roles(uuid),public.list_my_communities(),public.create_community_channel(uuid,text),public.create_community_voice(uuid,text),public.delete_community_channel(uuid),public.delete_community_voice(uuid),public.update_community_channel_details(uuid,uuid,text,text),public.update_community_voice_settings(uuid,uuid,text,integer) from public,anon;
grant execute on function public.list_community_custom_roles(uuid),public.list_my_communities(),public.create_community_channel(uuid,text),public.create_community_voice(uuid,text),public.delete_community_channel(uuid),public.delete_community_voice(uuid),public.update_community_channel_details(uuid,uuid,text,text),public.update_community_voice_settings(uuid,uuid,text,integer) to authenticated;

-- ===== upgrade_community_invite_permissions.sql =====
-- Отдельное право создавать и отзывать ссылки-приглашения.

alter table public.community_custom_roles add column if not exists can_manage_invites boolean not null default false;
create or replace function public.community_invite_manager(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=p_user_id and (c.owner_id=p_user_id or exists(select 1 from public.community_role_assignments a join public.community_custom_roles r on r.community_id=a.community_id and r.id=a.role_id where a.community_id=m.community_id and a.user_id=m.user_id and r.can_manage_invites)));
$$;
revoke all on function public.community_invite_manager(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_custom_role_invite_management(p_community_id uuid,p_role_id uuid,p_enabled boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() or p_enabled is null then raise exception 'Управлять правами ролей может только владелец'; end if;
 update public.community_custom_roles set can_manage_invites=p_enabled where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
revoke all on function public.set_custom_role_invite_management(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_custom_role_invite_management(uuid,uuid,boolean) to authenticated;

create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color,'can_moderate',r.can_moderate,'can_manage_channels',r.can_manage_channels,'can_manage_invites',r.can_manage_invites) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;


create or replace function public.create_community_invite(p_community_id uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_token uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or not public.community_invite_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять приглашениями';end if;
 delete from public.community_invites where community_id=p_community_id;
 insert into public.community_invites(community_id,expires_at) values(p_community_id,now()+interval '7 days') returning token into v_token;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_create','');
 return v_token;
end $$;

create or replace function public.revoke_community_invites(p_community_id uuid) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_revoked integer;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or not public.community_invite_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять приглашениями';end if;
 delete from public.community_invites where community_id=p_community_id;
 get diagnostics v_revoked=row_count;
 if v_revoked>0 then insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_revoke','');end if;
 return v_revoked>0;
end $$;

revoke all on function public.list_community_custom_roles(uuid),public.list_my_communities(),public.create_community_invite(uuid),public.revoke_community_invites(uuid) from public,anon;
grant execute on function public.list_community_custom_roles(uuid),public.list_my_communities(),public.create_community_invite(uuid),public.revoke_community_invites(uuid) to authenticated;

-- ===== upgrade_community_invite_options.sql =====
-- Настраиваемые приглашения без удаления существующих ссылок и участников.

alter table public.community_invites add column if not exists max_uses integer not null default 0;
alter table public.community_invites add column if not exists use_count integer not null default 0;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.community_invites'::regclass and conname='community_invites_uses_check') then
  alter table public.community_invites add constraint community_invites_uses_check check (max_uses in (0,1,5,10,25,50,100) and use_count>=0 and (max_uses=0 or use_count<=max_uses));
 end if;
end $$;
create or replace function public.create_community_invite_with_options(p_community_id uuid,p_duration_seconds integer,p_max_uses integer) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_token uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_invite_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять приглашениями';end if;
 if p_duration_seconds is null or p_duration_seconds not in (1800,3600,21600,43200,86400,604800) or p_max_uses is null or p_max_uses not in (0,1,5,10,25,50,100) then raise exception 'Неверные параметры приглашения';end if;
 delete from public.community_invites where community_id=p_community_id;
 insert into public.community_invites(community_id,expires_at,max_uses) values(p_community_id,now()+make_interval(secs=>p_duration_seconds),p_max_uses) returning token into v_token;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_create','Срок ' || p_duration_seconds::text || ' сек.; лимит ' || case when p_max_uses=0 then 'без ограничений' else p_max_uses::text end);
 return v_token;
end $$;
create or replace function public.join_community_invite(p_token uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_community uuid;
begin
 if auth.uid() is null then raise exception 'Для вступления войдите в аккаунт'; end if;
 select community_id into v_community from public.community_invites where token=p_token and expires_at>clock_timestamp();
 if v_community is null then raise exception 'Приглашение недействительно или истекло'; end if;
 perform 1 from public.communities where id=v_community for update;
 if not exists(select 1 from public.community_invites where token=p_token and community_id=v_community and expires_at>clock_timestamp() and (max_uses=0 or use_count<max_uses)) then raise exception 'Приглашение недействительно или истекло'; end if;
 if not exists(select 1 from public.community_members where community_id=v_community and user_id=auth.uid()) then
  if (select count(*) from public.community_members where community_id=v_community)>=101 then raise exception 'Сообщество заполнено'; end if;
  insert into public.community_members(community_id,user_id) values(v_community,auth.uid());
  insert into public.room_members(room_id,user_id) select room_id,auth.uid() from public.community_channels where community_id=v_community on conflict do nothing;
  update public.community_invites set use_count=use_count+1 where token=p_token;
 end if;
 return v_community;
end $$;
revoke all on function public.create_community_invite_with_options(uuid,integer,integer),public.join_community_invite(uuid) from public,anon,authenticated;
grant execute on function public.create_community_invite_with_options(uuid,integer,integer),public.join_community_invite(uuid) to authenticated;

-- ===== upgrade_community_slowmode.sql =====
-- Медленный режим текстовых каналов; сообщения и настройки существующих каналов сохраняются.

alter table public.community_channels add column if not exists slowmode_seconds integer not null default 0;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.community_channels'::regclass and conname='community_channels_slowmode_check') then
  alter table public.community_channels add constraint community_channels_slowmode_check check(slowmode_seconds in (0,5,10,15,30,60,120,300,600,900,1800,3600,7200,21600));
 end if;
end $$;
-- Отдельная запись не зависит от удаления сообщений или поддельного created_at.
create table if not exists public.community_slowmode_activity (
 room_id uuid not null references public.community_channels(room_id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 last_sent_at timestamptz not null,
 primary key(room_id,user_id)
);
alter table public.community_slowmode_activity enable row level security;
revoke all on public.community_slowmode_activity from public,anon,authenticated;
create or replace function public.enforce_community_slowmode() returns trigger language plpgsql security definer set search_path=public as $$
declare v_community uuid;v_seconds integer;v_last timestamptz;v_role text;
begin
 -- Авторизация отправки остаётся за RLS; не раскрываем сведения о чужом ограничении.
 if auth.uid() is null or auth.uid() is distinct from new.sender_id then return new;end if;
 select community_id,slowmode_seconds into v_community,v_seconds from public.community_channels where room_id=new.room_id for share;
 if v_community is null or v_seconds=0 or not public.can_send_message(new.room_id) then return new;end if;
 select role into v_role from public.community_members where community_id=v_community and user_id=auth.uid();
 if v_role='admin' or public.community_channel_manager(v_community,auth.uid()) or public.community_custom_moderator(v_community,auth.uid()) then return new;end if;
 insert into public.community_slowmode_activity(room_id,user_id,last_sent_at) values(new.room_id,auth.uid(),clock_timestamp())
 on conflict(room_id,user_id) do update set last_sent_at=clock_timestamp()
 where public.community_slowmode_activity.last_sent_at + make_interval(secs=>v_seconds) <= clock_timestamp()
 returning last_sent_at into v_last;
 if v_last is null then raise exception 'Медленный режим: подождите перед следующим сообщением';end if;
 return new;
end $$;
revoke all on function public.enforce_community_slowmode() from public,anon,authenticated;
drop trigger if exists enforce_community_slowmode on public.messages;
create trigger enforce_community_slowmode before insert on public.messages for each row execute function public.enforce_community_slowmode();
create or replace function public.list_community_channel_details(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',room_id,'topic',topic,'slowmode_seconds',slowmode_seconds) order by created_at,room_id) from public.community_channels where community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.update_community_channel_settings(p_community_id uuid,p_room_id uuid,p_name text,p_topic text,p_slowmode_seconds integer) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old_name text;v_old_topic text;v_old_slow integer;v_name text:=trim(p_name);v_topic text:=trim(p_topic);
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if v_topic is null or char_length(v_topic)>200 then raise exception 'Тема должна содержать не более 200 символов';end if;
 if p_slowmode_seconds is null or p_slowmode_seconds not in (0,5,10,15,30,60,120,300,600,900,1800,3600,7200,21600) then raise exception 'Недопустимый интервал медленного режима';end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 select r.name,cc.topic,cc.slowmode_seconds into v_old_name,v_old_topic,v_old_slow from public.community_channels cc join public.rooms r on r.id=cc.room_id where cc.community_id=p_community_id and cc.room_id=p_room_id for update of cc,r;
 if not found then raise exception 'Текстовый канал не найден в этом сообществе';end if;
 if v_old_name is distinct from v_name or v_old_topic is distinct from v_topic or v_old_slow is distinct from p_slowmode_seconds then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_channels set topic=v_topic,slowmode_seconds=p_slowmode_seconds where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'text_edit',v_name || case when v_old_slow is distinct from p_slowmode_seconds then ' — медленный режим: ' || p_slowmode_seconds::text || ' сек.' else '' end);
 end if;
end $$;
revoke all on function public.list_community_channel_details(uuid),public.update_community_channel_settings(uuid,uuid,text,text,integer) from public,anon,authenticated;
grant execute on function public.list_community_channel_details(uuid),public.update_community_channel_settings(uuid,uuid,text,text,integer) to authenticated;

-- ===== upgrade_community_categories.sql =====
-- Категории группируют текстовые и голосовые каналы, не изменяя доступ и не удаляя сообщения.

create table if not exists public.community_categories (
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id) on delete cascade,
 name text not null check(char_length(trim(name)) between 1 and 80),
 created_at timestamptz not null default now(),
 unique(community_id,id)
);
-- Порядок существующих категорий переносится без потери их прежнего порядка.
alter table public.community_categories add column if not exists sort_order bigint;
with ordered as (select id,row_number() over(partition by community_id order by coalesce(sort_order,9223372036854775807),created_at,id) n from public.community_categories)
update public.community_categories g set sort_order=ordered.n from ordered where g.id=ordered.id and g.sort_order is null;
alter table public.community_categories alter column sort_order set default 0;
alter table public.community_categories alter column sort_order set not null;
create index if not exists community_categories_order_idx on public.community_categories(community_id,created_at,id);
create index if not exists community_categories_sort_idx on public.community_categories(community_id,sort_order,created_at,id);
alter table public.community_categories enable row level security;
revoke all on public.community_categories from public,anon,authenticated;
alter table public.community_channels add column if not exists category_id uuid;
alter table public.community_voice_channels add column if not exists category_id uuid;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.community_channels'::regclass and conname='community_text_category_fk') then
  alter table public.community_channels add constraint community_text_category_fk foreign key(community_id,category_id) references public.community_categories(community_id,id) deferrable initially deferred;
 end if;
 if not exists(select 1 from pg_constraint where conrelid='public.community_voice_channels'::regclass and conname='community_voice_category_fk') then
  alter table public.community_voice_channels add constraint community_voice_category_fk foreign key(community_id,category_id) references public.community_categories(community_id,id) deferrable initially deferred;
 end if;
end $$;
alter table public.community_moderation_log drop constraint if exists community_moderation_log_action_check;
alter table public.community_moderation_log add constraint community_moderation_log_action_check check(action in ('ban','unban','member_join','member_leave','admin_grant','admin_revoke','role_create','role_delete','role_edit','role_permissions','role_assign','role_unassign','text_create','text_delete','text_edit','voice_create','voice_delete','voice_edit','invite_create','invite_revoke','settings_update','category_create','category_edit','category_delete','category_move','pin_add','pin_remove','message_delete','timeout_set','timeout_remove'));
create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.create_community_category(p_community_id uuid,p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_id uuid;v_name text:=trim(p_name);
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if (select count(*) from public.community_categories where community_id=p_community_id)>=50 then raise exception 'Не более 50 категорий';end if;
 insert into public.community_categories(community_id,name,sort_order) select p_community_id,v_name,coalesce(max(sort_order),0)+1 from public.community_categories where community_id=p_community_id returning id into v_id;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_create',v_name);
 return v_id;
end $$;
create or replace function public.reorder_community_category(p_community_id uuid,p_category_id uuid,p_direction integer) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_index bigint;v_other uuid;v_name text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_direction is null or p_direction not in (-1,1) then raise exception 'Недопустимое направление';end if;
 if not exists(select 1 from public.community_categories where community_id=p_community_id and id=p_category_id) then raise exception 'Категория не найдена';end if;
 -- Нормализуем позиции внутри блокировки сообщества, чтобы старые или равные значения не мешали перестановке.
 with ordered as (select id,row_number() over(order by sort_order,created_at,id) n from public.community_categories where community_id=p_community_id)
 update public.community_categories g set sort_order=ordered.n from ordered where g.id=ordered.id and g.sort_order is distinct from ordered.n;
 select sort_order,name into v_index,v_name from public.community_categories where community_id=p_community_id and id=p_category_id;
 select id into v_other from public.community_categories where community_id=p_community_id and sort_order=v_index+p_direction;
 if v_other is null then return false;end if;
 update public.community_categories set sort_order=case when id=p_category_id then v_index+p_direction else v_index end where community_id=p_community_id and id in (p_category_id,v_other);
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_edit',v_name || case when p_direction=-1 then ' — выше' else ' — ниже' end);
 return true;
end $$;
create or replace function public.rename_community_category(p_community_id uuid,p_category_id uuid,p_name text) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text:=trim(p_name);v_old text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 select name into v_old from public.community_categories where community_id=p_community_id and id=p_category_id for update;
 if not found then raise exception 'Категория не найдена';end if;
 if v_old is distinct from v_name then update public.community_categories set name=v_name where community_id=p_community_id and id=p_category_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_edit',v_name);end if;
end $$;
create or replace function public.delete_community_category(p_community_id uuid,p_category_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 select name into v_name from public.community_categories where community_id=p_community_id and id=p_category_id for update;
 if not found then raise exception 'Категория не найдена';end if;
 update public.community_channels set category_id=null where community_id=p_community_id and category_id=p_category_id;
 update public.community_voice_channels set category_id=null where community_id=p_community_id and category_id=p_category_id;
 delete from public.community_categories where community_id=p_community_id and id=p_category_id;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_delete',v_name);
end $$;
create or replace function public.set_community_channel_category(p_community_id uuid,p_room_id uuid,p_category_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old uuid;v_category text;v_room text;v_kind text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_category_id is not null then select name into v_category from public.community_categories where id=p_category_id and community_id=p_community_id; if not found then raise exception 'Категория не найдена в этом сообществе';end if;end if;
 select category_id into v_old from public.community_channels where community_id=p_community_id and room_id=p_room_id for update;
 if found then v_kind:='text';else select category_id into v_old from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id for update; if found then v_kind:='voice';end if;end if;
 if v_kind is null then raise exception 'Канал не найден в этом сообществе';end if;
 if v_old is distinct from p_category_id then
  if v_kind='text' then update public.community_channels set category_id=p_category_id where community_id=p_community_id and room_id=p_room_id;else update public.community_voice_channels set category_id=p_category_id where community_id=p_community_id and room_id=p_room_id;end if;
  select name into v_room from public.rooms where id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_move',coalesce(v_room,'') || ' — ' || coalesce(v_category,'без категории'));
 end if;
end $$;
revoke all on function public.list_my_communities(),public.create_community_category(uuid,text),public.reorder_community_category(uuid,uuid,integer),public.rename_community_category(uuid,uuid,text),public.delete_community_category(uuid,uuid),public.set_community_channel_category(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.list_my_communities(),public.create_community_category(uuid,text),public.reorder_community_category(uuid,uuid,integer),public.rename_community_category(uuid,uuid,text),public.delete_community_category(uuid,uuid),public.set_community_channel_category(uuid,uuid,uuid) to authenticated;

-- ===== upgrade_community_channel_order.sql =====
-- Порядок текстовых и голосовых каналов в пределах категории или списка без категории.

alter table public.community_channels add column if not exists sort_order bigint;
alter table public.community_voice_channels add column if not exists sort_order bigint;
with ordered as (select room_id,row_number() over(partition by community_id,category_id order by coalesce(sort_order,9223372036854775807),created_at,room_id) n from public.community_channels)
update public.community_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is null;
with ordered as (select room_id,row_number() over(partition by community_id,category_id order by coalesce(sort_order,9223372036854775807),created_at,room_id) n from public.community_voice_channels)
update public.community_voice_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is null;
alter table public.community_channels alter column sort_order set not null;
alter table public.community_voice_channels alter column sort_order set not null;
create index if not exists community_text_order_idx on public.community_channels(community_id,category_id,sort_order,created_at,room_id);
create index if not exists community_voice_order_idx on public.community_voice_channels(community_id,category_id,sort_order,created_at,room_id);
create or replace function public.assign_community_channel_order() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.sort_order is null then
  perform 1 from public.communities where id=new.community_id for update;
  if tg_table_name='community_channels' then
   select coalesce(max(sort_order),0)+1 into new.sort_order from public.community_channels where community_id=new.community_id and category_id is not distinct from new.category_id;
  else
   select coalesce(max(sort_order),0)+1 into new.sort_order from public.community_voice_channels where community_id=new.community_id and category_id is not distinct from new.category_id;
  end if;
 end if;
 return new;
end $$;
revoke all on function public.assign_community_channel_order() from public,anon,authenticated;
drop trigger if exists assign_community_channel_order on public.community_channels;
create trigger assign_community_channel_order before insert on public.community_channels for each row execute function public.assign_community_channel_order();
drop trigger if exists assign_community_voice_order on public.community_voice_channels;
create trigger assign_community_voice_order before insert on public.community_voice_channels for each row execute function public.assign_community_channel_order();

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.sort_order,cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.sort_order,vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;

create or replace function public.set_community_channel_category(p_community_id uuid,p_room_id uuid,p_category_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old uuid;v_category text;v_room text;v_kind text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_category_id is not null then select name into v_category from public.community_categories where id=p_category_id and community_id=p_community_id; if not found then raise exception 'Категория не найдена в этом сообществе';end if;end if;
 select category_id into v_old from public.community_channels where community_id=p_community_id and room_id=p_room_id for update;
 if found then v_kind:='text';else select category_id into v_old from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id for update; if found then v_kind:='voice';end if;end if;
 if v_kind is null then raise exception 'Канал не найден в этом сообществе';end if;
 if v_old is distinct from p_category_id then
  if v_kind='text' then update public.community_channels set category_id=p_category_id,sort_order=(select coalesce(max(x.sort_order),0)+1 from public.community_channels x where x.community_id=p_community_id and x.category_id is not distinct from p_category_id) where community_id=p_community_id and room_id=p_room_id;else update public.community_voice_channels set category_id=p_category_id,sort_order=(select coalesce(max(x.sort_order),0)+1 from public.community_voice_channels x where x.community_id=p_community_id and x.category_id is not distinct from p_category_id) where community_id=p_community_id and room_id=p_room_id;end if;
  select name into v_room from public.rooms where id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_move',coalesce(v_room,'') || ' — ' || coalesce(v_category,'без категории'));
 end if;
end $$;
create or replace function public.reorder_community_channel(p_community_id uuid,p_room_id uuid,p_direction integer) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_category uuid;v_index bigint;v_other uuid;v_kind text;v_name text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_direction is null or p_direction not in (-1,1) then raise exception 'Недопустимое направление';end if;
 select category_id into v_category from public.community_channels where community_id=p_community_id and room_id=p_room_id for update;
 if found then v_kind:='text';else select category_id into v_category from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id for update;if found then v_kind:='voice';end if;end if;
 if v_kind is null then raise exception 'Канал не найден в этом сообществе';end if;
 if v_kind='text' then
  with ordered as (select room_id,row_number() over(order by sort_order,created_at,room_id) n from public.community_channels where community_id=p_community_id and category_id is not distinct from v_category)
  update public.community_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is distinct from ordered.n;
  select sort_order into v_index from public.community_channels where community_id=p_community_id and room_id=p_room_id;
  select room_id into v_other from public.community_channels where community_id=p_community_id and category_id is not distinct from v_category and sort_order=v_index+p_direction;
  if v_other is null then return false;end if;
  update public.community_channels set sort_order=case when room_id=p_room_id then v_index+p_direction else v_index end where community_id=p_community_id and room_id in (p_room_id,v_other);
 else
  with ordered as (select room_id,row_number() over(order by sort_order,created_at,room_id) n from public.community_voice_channels where community_id=p_community_id and category_id is not distinct from v_category)
  update public.community_voice_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is distinct from ordered.n;
  select sort_order into v_index from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id;
  select room_id into v_other from public.community_voice_channels where community_id=p_community_id and category_id is not distinct from v_category and sort_order=v_index+p_direction;
  if v_other is null then return false;end if;
  update public.community_voice_channels set sort_order=case when room_id=p_room_id then v_index+p_direction else v_index end where community_id=p_community_id and room_id in (p_room_id,v_other);
 end if;
 select name into v_name from public.rooms where id=p_room_id;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),case when v_kind='text' then 'text_edit' else 'voice_edit' end,coalesce(v_name,'') || case when p_direction=-1 then ' — выше' else ' — ниже' end);
 return true;
end $$;
revoke all on function public.list_my_communities(),public.set_community_channel_category(uuid,uuid,uuid),public.reorder_community_channel(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.list_my_communities(),public.set_community_channel_category(uuid,uuid,uuid),public.reorder_community_channel(uuid,uuid,integer) to authenticated;

-- ===== upgrade_community_pins.sql =====
-- Закреплённые сообщения текстовых каналов. Обычные сообщения не изменяются.

alter table public.community_moderation_log drop constraint if exists community_moderation_log_action_check;
alter table public.community_moderation_log add constraint community_moderation_log_action_check check(action in ('ban','unban','member_join','member_leave','admin_grant','admin_revoke','role_create','role_delete','role_edit','role_permissions','role_assign','role_unassign','text_create','text_delete','text_edit','voice_create','voice_delete','voice_edit','invite_create','invite_revoke','settings_update','category_create','category_edit','category_delete','category_move','pin_add','pin_remove','message_delete','timeout_set','timeout_remove'));
create table if not exists public.community_pinned_messages (
 room_id uuid not null references public.community_channels(room_id) on delete cascade,
 message_id uuid not null references public.messages(id) on delete cascade,
 pinned_by uuid references public.profiles(id) on delete set null,
 pinned_at timestamptz not null default now(),
 primary key(room_id,message_id)
);
create index if not exists community_pins_room_recent_idx on public.community_pinned_messages(room_id,pinned_at desc,message_id);
alter table public.community_pinned_messages enable row level security;
revoke all on public.community_pinned_messages from public,anon,authenticated;
create or replace function public.community_pin_manager(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=p_user_id and (c.owner_id=p_user_id or m.role='admin' or public.community_custom_moderator(p_community_id,p_user_id) or public.community_channel_manager(p_community_id,p_user_id)));
$$;
revoke all on function public.community_pin_manager(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_community_message_pin(p_room_id uuid,p_message_id uuid,p_pinned boolean) returns boolean language plpgsql security definer set search_path=public as $$
declare v_community uuid;v_owner uuid;v_changed integer;v_room_name text;
begin
 if auth.uid() is null or p_pinned is null then raise exception 'Требуется авторизация и корректное действие';end if;
 select community_id into v_community from public.community_channels where room_id=p_room_id;
 select owner_id into v_owner from public.communities where id=v_community for update;
 if v_owner is null or not public.community_pin_manager(v_community,auth.uid()) or not public.is_room_member(p_room_id) then raise exception 'Нет права управлять закреплёнными сообщениями';end if;
 if not exists(select 1 from public.messages where id=p_message_id and room_id=p_room_id) then raise exception 'Сообщение не найдено в этом канале';end if;
 if p_pinned then
  if not exists(select 1 from public.community_pinned_messages where room_id=p_room_id and message_id=p_message_id) and (select count(*) from public.community_pinned_messages where room_id=p_room_id)>=50 then raise exception 'Не более 50 закреплённых сообщений в канале';end if;
  insert into public.community_pinned_messages(room_id,message_id,pinned_by) values(p_room_id,p_message_id,auth.uid()) on conflict do nothing;
 else delete from public.community_pinned_messages where room_id=p_room_id and message_id=p_message_id;end if;
 get diagnostics v_changed=row_count;
 if v_changed>0 then
  select name into v_room_name from public.rooms where id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(v_community,auth.uid(),case when p_pinned then 'pin_add' else 'pin_remove' end,coalesce(v_room_name,''));
 end if;
 return v_changed>0;
end $$;
create or replace function public.list_community_pinned_messages(p_room_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_community uuid;
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 select community_id into v_community from public.community_channels where room_id=p_room_id;
 if v_community is null or not public.is_room_member(p_room_id) or not exists(select 1 from public.community_members where community_id=v_community and user_id=auth.uid()) then raise exception 'Канал недоступен';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'sender_id',m.sender_id,'author',p.nickname,'content',m.content,'file_name',m.file_name,'created_at',m.created_at,'pinned_at',pm.pinned_at) order by pm.pinned_at desc,pm.message_id) from public.community_pinned_messages pm join public.messages m on m.id=pm.message_id and m.room_id=pm.room_id left join public.profiles p on p.id=m.sender_id where pm.room_id=p_room_id),'[]'::jsonb);
end $$;

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'can_manage_pins',public.community_pin_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.sort_order,cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.sort_order,vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;

revoke all on function public.set_community_message_pin(uuid,uuid,boolean),public.list_community_pinned_messages(uuid),public.list_my_communities() from public,anon,authenticated;
grant execute on function public.set_community_message_pin(uuid,uuid,boolean),public.list_community_pinned_messages(uuid),public.list_my_communities() to authenticated;

-- ===== upgrade_message_history_search.sql =====
-- Поиск по всей доступной истории конкретного чата без выгрузки всей переписки.

create or replace function public.search_room_messages(p_room_id uuid,p_query text,p_before_created_at timestamptz default null,p_before_id uuid default null) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_query text:=trim(p_query);v_result jsonb;
begin
 if auth.uid() is null or p_room_id is null or not public.is_room_member(p_room_id) then raise exception 'Чат недоступен';end if;
 if v_query is null or char_length(v_query) not between 2 and 100 then raise exception 'Поисковый запрос должен содержать от 2 до 100 символов';end if;
 if (p_before_created_at is null) <> (p_before_id is null) then raise exception 'Неверная страница поиска';end if;
 with matches as (
  select m.id,m.sender_id,m.content,m.file_name,m.created_at,p.nickname
  from public.messages m left join public.profiles p on p.id=m.sender_id
  where m.room_id=p_room_id and (p_before_created_at is null or (m.created_at,m.id)<(p_before_created_at,p_before_id))
   and (position(lower(v_query) in lower(coalesce(m.content,'')))>0 or position(lower(v_query) in lower(coalesce(m.file_name,'')))>0 or position(lower(v_query) in lower(coalesce(p.nickname,'')))>0)
  order by m.created_at desc,m.id desc limit 51
 ), numbered as (select *,row_number() over(order by created_at desc,id desc) n from matches)
 select jsonb_build_object('items',coalesce(jsonb_agg(jsonb_build_object('id',id,'sender_id',sender_id,'author',nickname,'content',(case when position(lower(v_query) in lower(content))>201 then '…' else '' end) || substring(content from greatest(1,position(lower(v_query) in lower(content))-200) for 1000) || (case when char_length(content)>greatest(1,position(lower(v_query) in lower(content))-200)+999 then '…' else '' end),'file_name',file_name,'created_at',created_at) order by created_at desc,id desc) filter(where n<=50),'[]'::jsonb),'has_more',count(*)>50) into v_result from numbered;
 return v_result;
end $$;
revoke all on function public.search_room_messages(uuid,text,timestamptz,uuid) from public,anon,authenticated;
grant execute on function public.search_room_messages(uuid,text,timestamptz,uuid) to authenticated;

-- ===== upgrade_message_context.sql =====
-- Ограниченный просмотр сообщений вокруг найденного результата без загрузки всей истории.

create or replace function public.get_room_message_context(p_room_id uuid,p_message_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_created_at timestamptz;v_result jsonb;
begin
 if auth.uid() is null or p_room_id is null or not public.is_room_member(p_room_id) then raise exception 'Чат недоступен';end if;
 select created_at into v_created_at from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено в этом чате';end if;
 with before_messages as (select m.* from public.messages m where m.room_id=p_room_id and (m.created_at,m.id)<(v_created_at,p_message_id) order by m.created_at desc,m.id desc limit 10),
 after_messages as (select m.* from public.messages m where m.room_id=p_room_id and (m.created_at,m.id)>(v_created_at,p_message_id) order by m.created_at,m.id limit 10),
 nearby as (select * from before_messages union all select * from public.messages where room_id=p_room_id and id=p_message_id union all select * from after_messages)
 select coalesce(jsonb_agg(jsonb_build_object('id',n.id,'author',p.nickname,'content',n.content,'file_name',n.file_name,'created_at',n.created_at,'edited_at',n.edited_at) order by n.created_at,n.id),'[]'::jsonb) into v_result from nearby n left join public.profiles p on p.id=n.sender_id;
 return v_result;
end $$;
revoke all on function public.get_room_message_context(uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_room_message_context(uuid,uuid) to authenticated;

-- ===== upgrade_community_message_permissions.sql =====
-- Отдельное право на модерацию сообщений в текстовых каналах сообщества.

alter table public.community_custom_roles add column if not exists can_manage_messages boolean not null default false;
alter table public.community_moderation_log drop constraint if exists community_moderation_log_action_check;
alter table public.community_moderation_log add constraint community_moderation_log_action_check check(action in ('ban','unban','member_join','member_leave','admin_grant','admin_revoke','role_create','role_delete','role_edit','role_permissions','role_assign','role_unassign','text_create','text_delete','text_edit','voice_create','voice_delete','voice_edit','invite_create','invite_revoke','settings_update','category_create','category_edit','category_delete','category_move','pin_add','pin_remove','message_delete','timeout_set','timeout_remove'));
create or replace function public.community_message_manager(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=p_user_id and (c.owner_id=p_user_id or m.role='admin' or exists(select 1 from public.community_role_assignments a join public.community_custom_roles r on r.community_id=a.community_id and r.id=a.role_id where a.community_id=m.community_id and a.user_id=m.user_id and r.can_manage_messages)));
$$;
revoke all on function public.community_message_manager(uuid,uuid) from public,anon,authenticated;
create or replace function public.community_pin_manager(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select public.community_message_manager(p_community_id,p_user_id) or public.community_custom_moderator(p_community_id,p_user_id) or public.community_channel_manager(p_community_id,p_user_id);
$$;
revoke all on function public.community_pin_manager(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_custom_role_message_management(p_community_id uuid,p_role_id uuid,p_enabled boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() or p_enabled is null then raise exception 'Управлять правами ролей может только владелец';end if;
 update public.community_custom_roles set can_manage_messages=p_enabled where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена';end if;
end $$;
revoke all on function public.set_custom_role_message_management(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_custom_role_message_management(uuid,uuid,boolean) to authenticated;
create or replace function public.moderate_delete_community_message(p_room_id uuid,p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_community uuid;v_owner uuid;v_sender uuid;v_name text;
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 select community_id into v_community from public.community_channels where room_id=p_room_id;
 select owner_id into v_owner from public.communities where id=v_community for update;
 if v_owner is null or not public.community_message_manager(v_community,auth.uid()) or not public.is_room_member(p_room_id) then raise exception 'Нет права управлять сообщениями';end if;
 select sender_id into v_sender from public.messages where id=p_message_id and room_id=p_room_id for update;
 if not found then raise exception 'Сообщение не найдено в этом канале';end if;
 delete from public.messages where id=p_message_id and room_id=p_room_id;
 select name into v_name from public.rooms where id=p_room_id;
 insert into public.community_moderation_log(community_id,actor_id,target_id,action,reason) values(v_community,auth.uid(),v_sender,'message_delete',coalesce(v_name,''));
end $$;
revoke all on function public.moderate_delete_community_message(uuid,uuid) from public,anon,authenticated;
grant execute on function public.moderate_delete_community_message(uuid,uuid) to authenticated;

create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color,'can_moderate',r.can_moderate,'can_manage_channels',r.can_manage_channels,'can_manage_invites',r.can_manage_invites,'can_manage_messages',r.can_manage_messages) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;


create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'can_manage_pins',public.community_pin_manager(c.id,auth.uid()),'can_manage_messages',public.community_message_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.sort_order,cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.sort_order,vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;

-- Управляющие сообщениями, как и другие модераторы, не ограничиваются медленным режимом.
create or replace function public.enforce_community_slowmode() returns trigger language plpgsql security definer set search_path=public as $$
declare v_community uuid;v_seconds integer;v_last timestamptz;v_role text;
begin
 -- Авторизация отправки остаётся за RLS; не раскрываем сведения о чужом ограничении.
 if auth.uid() is null or auth.uid() is distinct from new.sender_id then return new;end if;
 select community_id,slowmode_seconds into v_community,v_seconds from public.community_channels where room_id=new.room_id for share;
 if v_community is null or v_seconds=0 or not public.can_send_message(new.room_id) then return new;end if;
 select role into v_role from public.community_members where community_id=v_community and user_id=auth.uid();
 if v_role='admin' or public.community_channel_manager(v_community,auth.uid()) or public.community_custom_moderator(v_community,auth.uid()) or public.community_message_manager(v_community,auth.uid()) then return new;end if;
 insert into public.community_slowmode_activity(room_id,user_id,last_sent_at) values(new.room_id,auth.uid(),clock_timestamp())
 on conflict(room_id,user_id) do update set last_sent_at=clock_timestamp()
 where public.community_slowmode_activity.last_sent_at + make_interval(secs=>v_seconds) <= clock_timestamp()
 returning last_sent_at into v_last;
 if v_last is null then raise exception 'Медленный режим: подождите перед следующим сообщением';end if;
 return new;
end $$;
revoke all on function public.enforce_community_slowmode() from public,anon,authenticated;
revoke all on function public.list_community_custom_roles(uuid),public.list_my_communities() from public,anon,authenticated;
grant execute on function public.list_community_custom_roles(uuid),public.list_my_communities() to authenticated;

-- ===== upgrade_community_timeouts.sql =====
-- Временное ограничение общения в сообществе без удаления участника и истории.

create table if not exists public.community_timeouts (
 community_id uuid not null references public.communities(id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 timeout_until timestamptz not null,
 primary key(community_id,user_id)
);
alter table public.community_timeouts enable row level security;
revoke all on public.community_timeouts from public,anon,authenticated;
alter table public.community_moderation_log drop constraint if exists community_moderation_log_action_check;
alter table public.community_moderation_log add constraint community_moderation_log_action_check check(action in ('ban','unban','member_join','member_leave','admin_grant','admin_revoke','role_create','role_delete','role_edit','role_permissions','role_assign','role_unassign','text_create','text_delete','text_edit','voice_create','voice_delete','voice_edit','invite_create','invite_revoke','settings_update','category_create','category_edit','category_delete','category_move','pin_add','pin_remove','message_delete','timeout_set','timeout_remove'));
create or replace function public.community_timeout_active(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_timeouts where community_id=p_community_id and user_id=p_user_id and timeout_until>now());
$$;
revoke all on function public.community_timeout_active(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_community_timeout(p_community_id uuid,p_user_id uuid,p_duration_seconds integer,p_reason text default '') returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_actor_role text;v_target_role text;v_reason text:=trim(coalesce(p_reason,''));v_changed integer;
begin
 if auth.uid() is null or p_user_id is null or p_duration_seconds is null or p_duration_seconds not in (0,60,300,600,3600,86400,604800,2419200) or char_length(v_reason)>200 then raise exception 'Неверные параметры ограничения';end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 select role into v_actor_role from public.community_members where community_id=p_community_id and user_id=auth.uid();
 select role into v_target_role from public.community_members where community_id=p_community_id and user_id=p_user_id;
 if v_owner is null or v_actor_role is null or (v_owner<>auth.uid() and v_actor_role<>'admin' and not public.community_custom_moderator(p_community_id,auth.uid())) then raise exception 'Недостаточно прав';end if;
 if v_target_role is null or p_user_id=v_owner or p_user_id=auth.uid() or (v_owner<>auth.uid() and (v_target_role='admin' or public.community_custom_moderator(p_community_id,p_user_id))) then raise exception 'Нельзя ограничить этого участника';end if;
 if p_duration_seconds=0 then
  delete from public.community_timeouts where community_id=p_community_id and user_id=p_user_id;
  get diagnostics v_changed=row_count;
  if v_changed>0 then insert into public.community_moderation_log(community_id,actor_id,target_id,action,reason) values(p_community_id,auth.uid(),p_user_id,'timeout_remove',v_reason);end if;
 else
  insert into public.community_timeouts(community_id,user_id,timeout_until) values(p_community_id,p_user_id,now()+make_interval(secs=>p_duration_seconds)) on conflict(community_id,user_id) do update set timeout_until=excluded.timeout_until;
  delete from public.voice_sessions where user_id=p_user_id and room_id in (select room_id from public.community_voice_channels where community_id=p_community_id);
  insert into public.community_moderation_log(community_id,actor_id,target_id,action,reason) values(p_community_id,auth.uid(),p_user_id,'timeout_set',p_duration_seconds::text || ' сек.' || case when v_reason<>'' then ' — ' || v_reason else '' end);
 end if;
end $$;
revoke all on function public.set_community_timeout(uuid,uuid,integer,text) from public,anon,authenticated;
grant execute on function public.set_community_timeout(uuid,uuid,integer,text) to authenticated;
create or replace function public.can_send_message(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.rooms r join public.room_members m on m.room_id=r.id where r.id=p_room_id and m.user_id=auth.uid()
  and (r.type<>'direct' or public.direct_contact_allowed(r.id))
  and (r.type<>'channel' or r.created_by=auth.uid() or m.role='admin' or exists(select 1 from public.community_channels cc join public.community_members cm on cm.community_id=cc.community_id where cc.room_id=r.id and cm.user_id=auth.uid()))
  and not exists(select 1 from public.community_channels cc where cc.room_id=r.id and public.community_timeout_active(cc.community_id,auth.uid())));
$$;

create or replace function public.toggle_message_reaction(p_message_id uuid,p_emoji text) returns boolean language plpgsql security definer set search_path=public as $$
declare v_added boolean;
begin
  if auth.uid() is null or p_emoji not in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎') or p_emoji is null then raise exception 'Недопустимая реакция'; end if;
  if not exists(select 1 from public.messages where id=p_message_id and public.is_room_member(room_id)) then raise exception 'Сообщение недоступно'; end if;
  if exists(select 1 from public.messages m join public.rooms r on r.id=m.room_id where m.id=p_message_id and r.type='direct' and not public.direct_contact_allowed(r.id)) then raise exception 'Действие недоступно'; end if;
  -- Блокировка исключает гонку двух переключений одного пользователя.
  perform 1 from public.messages where id=p_message_id for update;
  delete from public.message_reactions where message_id=p_message_id and user_id=auth.uid() and emoji=p_emoji;
  if found then return false; end if;
  if exists(select 1 from public.messages m join public.community_channels cc on cc.room_id=m.room_id where m.id=p_message_id and public.community_timeout_active(cc.community_id,auth.uid())) then raise exception 'Действует временное ограничение общения';end if;
  insert into public.message_reactions(message_id,user_id,emoji) values(p_message_id,auth.uid(),p_emoji);
  return true;
end $$;

create or replace function public.join_voice_channel(p_room_id uuid,p_session_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare v_limit integer;v_community uuid;
begin
 if auth.uid() is null or p_session_id is null then raise exception 'Требуется авторизация';end if;
 select community_id into v_community from public.community_voice_channels where room_id=p_room_id;
 perform 1 from public.communities where id=v_community for share;
 if public.community_timeout_active(v_community,auth.uid()) then raise exception 'Действует временное ограничение общения';end if;
 select user_limit into v_limit from public.community_voice_channels where room_id=p_room_id for update;
 if not found or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Нет доступа к голосовому каналу';end if;
 delete from public.voice_sessions where room_id=p_room_id and expires_at<=now();
 if exists(select 1 from public.voice_sessions where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Вы уже вошли в этот канал на другом устройстве';end if;
 if (select count(*) from public.voice_sessions where room_id=p_room_id)>=v_limit then raise exception 'Голосовой канал заполнен (лимит: %)',v_limit;end if;
 insert into public.voice_sessions values(p_room_id,auth.uid(),p_session_id,now()+interval '90 seconds');
 return public.voice_channel_roster(p_room_id);
end $$;

create or replace function public.list_community_members(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',m.user_id,'role',m.role,'name',p.nickname,'username',p.username,'avatar_path',p.avatar_path,'avatar_color',p.avatar_color,'can_moderate',public.community_custom_moderator(p_community_id,m.user_id),'timeout_until',case when m.user_id=auth.uid() or exists(select 1 from public.community_members actor join public.communities c on c.id=actor.community_id where actor.community_id=p_community_id and actor.user_id=auth.uid() and (c.owner_id=auth.uid() or actor.role='admin' or public.community_custom_moderator(p_community_id,auth.uid()))) then (select t.timeout_until from public.community_timeouts t where t.community_id=p_community_id and t.user_id=m.user_id and t.timeout_until>now()) else null end) order by p.nickname) from public.community_members m join public.profiles p on p.id=m.user_id where m.community_id=p_community_id),'[]'::jsonb);
end $$;

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'can_manage_pins',public.community_pin_manager(c.id,auth.uid()),'can_manage_messages',public.community_message_manager(c.id,auth.uid()),'timeout_until',(select t.timeout_until from public.community_timeouts t where t.community_id=c.id and t.user_id=auth.uid() and t.timeout_until>now()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.sort_order,cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.sort_order,vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;


revoke all on function public.can_send_message(uuid),public.toggle_message_reaction(uuid,text),public.join_voice_channel(uuid,uuid),public.list_community_members(uuid),public.list_my_communities() from public,anon,authenticated;
grant execute on function public.can_send_message(uuid),public.toggle_message_reaction(uuid,text),public.join_voice_channel(uuid,uuid),public.list_community_members(uuid),public.list_my_communities() to authenticated;

-- ===== upgrade_message_edit_conflicts.sql =====
-- Условное редактирование не перезаписывает изменения с другой вкладки/устройства.

create or replace function public.edit_message_if_unchanged(p_message_id uuid,p_content text,p_expected_content text,p_expected_edited_at timestamptz) returns boolean language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or p_message_id is null or p_content is null or p_expected_content is null or char_length(trim(p_content)) not between 1 and 4000 then raise exception 'Введите сообщение длиной до 4000 символов';end if;
 update public.messages set content=trim(p_content),edited_at=clock_timestamp()
 where id=p_message_id and sender_id=auth.uid() and public.can_send_message(room_id)
   and content=p_expected_content and edited_at is not distinct from p_expected_edited_at;
 return found;
end $$;
revoke all on function public.edit_message_if_unchanged(uuid,text,text,timestamptz) from public,anon,authenticated;
grant execute on function public.edit_message_if_unchanged(uuid,text,text,timestamptz) to authenticated;

-- ===== upgrade_message_unread.sql =====
-- Личный указатель прочтения; чужие указатели через API недоступны.

create table if not exists public.room_read_positions (
 room_id uuid not null,
 user_id uuid not null,
 last_created_at timestamptz not null,
 last_message_id uuid not null,
 primary key(room_id,user_id),
 foreign key(room_id,user_id) references public.room_members(room_id,user_id) on delete cascade
);
alter table public.room_read_positions enable row level security;
revoke all on public.room_read_positions from public,anon,authenticated;
create index if not exists messages_room_read_order_idx on public.messages(room_id,created_at desc,id desc);
create or replace function public.mark_room_read(p_room_id uuid,p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_time timestamptz;
begin
 if auth.uid() is null or p_room_id is null or p_message_id is null then raise exception 'Требуется авторизация и сообщение';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Чат недоступен';end if;
 select created_at into v_time from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id) values(p_room_id,auth.uid(),v_time,p_message_id)
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id);
end $$;
create or replace function public.list_my_unread_counts() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('room_id',x.room_id,'count',x.n)),'[]'::jsonb)
 from (select rm.room_id,(select count(*) from (select 1 from public.messages m
   where m.room_id=rm.room_id and m.sender_id<>auth.uid()
     and (case when rp.last_created_at is null then m.created_at>=rm.joined_at else (m.created_at,m.id)>(rp.last_created_at,rp.last_message_id) end)
   order by m.created_at desc,m.id desc limit 100) recent) n
 from public.room_members rm left join public.room_read_positions rp on rp.room_id=rm.room_id and rp.user_id=rm.user_id
 where rm.user_id=auth.uid() and not exists(select 1 from public.community_voice_channels vc where vc.room_id=rm.room_id)) x where x.n>0;
$$;
revoke all on function public.mark_room_read(uuid,uuid),public.list_my_unread_counts() from public,anon,authenticated;
grant execute on function public.mark_room_read(uuid,uuid),public.list_my_unread_counts() to authenticated;

-- ===== upgrade_message_mark_unread.sql =====
-- Личный переход к непрочитанным с выбранного сообщения без изменения истории.

alter table public.room_read_positions add column if not exists include_cursor boolean not null default false;
create or replace function public.mark_room_read(p_room_id uuid,p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_time timestamptz;
begin
 if auth.uid() is null or p_room_id is null or p_message_id is null then raise exception 'Требуется авторизация и сообщение';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Чат недоступен';end if;
 select created_at into v_time from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id) values(p_room_id,auth.uid(),v_time,p_message_id)
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=false
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id)
    or ((excluded.last_created_at,excluded.last_message_id)=(room_read_positions.last_created_at,room_read_positions.last_message_id) and room_read_positions.include_cursor);
end $$;
create or replace function public.list_my_unread_counts() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('room_id',x.room_id,'count',x.n)),'[]'::jsonb)
 from (select rm.room_id,(select count(*) from (select 1 from public.messages m
   where m.room_id=rm.room_id and m.sender_id<>auth.uid()
     and (case when rp.last_created_at is null then m.created_at>=rm.joined_at when rp.include_cursor then (m.created_at,m.id)>=(rp.last_created_at,rp.last_message_id) else (m.created_at,m.id)>(rp.last_created_at,rp.last_message_id) end)
   order by m.created_at desc,m.id desc limit 100) recent) n
 from public.room_members rm left join public.room_read_positions rp on rp.room_id=rm.room_id and rp.user_id=rm.user_id
 where rm.user_id=auth.uid() and not exists(select 1 from public.community_voice_channels vc where vc.room_id=rm.room_id)) x where x.n>0;
$$;
create or replace function public.mark_room_unread(p_room_id uuid,p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_time timestamptz;
begin
 if auth.uid() is null or p_room_id is null or p_message_id is null then raise exception 'Требуется авторизация и сообщение';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Чат недоступен';end if;
 select created_at into v_time from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id,include_cursor) values(p_room_id,auth.uid(),v_time,p_message_id,true)
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=true;
end $$;
revoke all on function public.mark_room_unread(uuid,uuid),public.mark_room_read(uuid,uuid),public.list_my_unread_counts() from public,anon,authenticated;
grant execute on function public.mark_room_unread(uuid,uuid),public.mark_room_read(uuid,uuid),public.list_my_unread_counts() to authenticated;

-- ===== upgrade_message_read_all.sql =====
-- Явная отметка текущего состояния чата или текстовых каналов сообщества.

create or replace function public.mark_room_latest_read(p_room_id uuid) returns integer language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
 if auth.uid() is null or p_room_id is null then raise exception 'Требуется авторизация и чат';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found or exists(select 1 from public.community_voice_channels where room_id=p_room_id) then raise exception 'Чат недоступен';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id,include_cursor)
 select p_room_id,auth.uid(),m.created_at,m.id,false from public.messages m where m.room_id=p_room_id order by m.created_at desc,m.id desc limit 1
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=false
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id)
    or ((excluded.last_created_at,excluded.last_message_id)=(room_read_positions.last_created_at,room_read_positions.last_message_id) and room_read_positions.include_cursor);
 get diagnostics v_count=row_count;return v_count;
end $$;
create or replace function public.mark_community_read(p_community_id uuid) returns integer language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
 if auth.uid() is null or p_community_id is null then raise exception 'Требуется авторизация и сообщество';end if;
 perform 1 from public.community_members where community_id=p_community_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Сообщество недоступно';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id,include_cursor)
 select cc.room_id,auth.uid(),m.created_at,m.id,false from public.community_channels cc
 join public.room_members rm on rm.room_id=cc.room_id and rm.user_id=auth.uid()
 cross join lateral (select id,created_at from public.messages where room_id=cc.room_id order by created_at desc,id desc limit 1) m
 where cc.community_id=p_community_id order by cc.room_id
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=false
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id)
    or ((excluded.last_created_at,excluded.last_message_id)=(room_read_positions.last_created_at,room_read_positions.last_message_id) and room_read_positions.include_cursor);
 get diagnostics v_count=row_count;return v_count;
end $$;
revoke all on function public.mark_room_latest_read(uuid),public.mark_community_read(uuid) from public,anon,authenticated;
grant execute on function public.mark_room_latest_read(uuid),public.mark_community_read(uuid) to authenticated;

-- Обновить кэш PostgREST после изменения функций и таблиц.
notify pgrst, 'reload schema';
commit;
