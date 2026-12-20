-- Отдельное право управлять каналами; роли по умолчанию не получают его автоматически.
begin;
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
commit;
