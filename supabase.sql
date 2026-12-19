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
