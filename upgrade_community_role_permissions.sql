-- Первая настраиваемая привилегия ролей. По умолчанию новые и старые роли без прав.
begin;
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
commit;
