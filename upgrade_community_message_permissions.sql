-- Отдельное право на модерацию сообщений в текстовых каналах сообщества.
begin;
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
commit;
