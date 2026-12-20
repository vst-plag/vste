-- Расширение журнала: только новые действия, старые записи остаются без изменений.
begin;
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
commit;
