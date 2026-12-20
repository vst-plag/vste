-- Временное ограничение общения в сообществе без удаления участника и истории.
begin;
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
commit;
