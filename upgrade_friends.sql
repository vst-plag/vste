-- Друзья и заявки. Выполните после upgrade_discord_features.sql. Чаты не удаляются.
begin;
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
commit;
