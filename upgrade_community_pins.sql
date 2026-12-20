-- Закреплённые сообщения текстовых каналов. Обычные сообщения не изменяются.
begin;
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
commit;
