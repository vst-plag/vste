-- Выполните после upgrade_channel_roles.sql. Существующие каналы не изменяются.
begin;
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
commit;
