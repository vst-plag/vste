-- Выполнить после upgrade_group_calls.sql, upgrade_communities.sql и upgrade_community_settings_deletion.sql.
begin;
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
commit;
