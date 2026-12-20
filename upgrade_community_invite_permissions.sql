-- Отдельное право создавать и отзывать ссылки-приглашения.
begin;
alter table public.community_custom_roles add column if not exists can_manage_invites boolean not null default false;
create or replace function public.community_invite_manager(p_community_id uuid,p_user_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=p_user_id and (c.owner_id=p_user_id or exists(select 1 from public.community_role_assignments a join public.community_custom_roles r on r.community_id=a.community_id and r.id=a.role_id where a.community_id=m.community_id and a.user_id=m.user_id and r.can_manage_invites)));
$$;
revoke all on function public.community_invite_manager(uuid,uuid) from public,anon,authenticated;
create or replace function public.set_custom_role_invite_management(p_community_id uuid,p_role_id uuid,p_enabled boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() or p_enabled is null then raise exception 'Управлять правами ролей может только владелец'; end if;
 update public.community_custom_roles set can_manage_invites=p_enabled where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
revoke all on function public.set_custom_role_invite_management(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_custom_role_invite_management(uuid,uuid,boolean) to authenticated;

create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color,'can_moderate',r.can_moderate,'can_manage_channels',r.can_manage_channels,'can_manage_invites',r.can_manage_invites) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;


create or replace function public.create_community_invite(p_community_id uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_token uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or not public.community_invite_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять приглашениями';end if;
 delete from public.community_invites where community_id=p_community_id;
 insert into public.community_invites(community_id,expires_at) values(p_community_id,now()+interval '7 days') returning token into v_token;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_create','');
 return v_token;
end $$;

create or replace function public.revoke_community_invites(p_community_id uuid) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_revoked integer;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or not public.community_invite_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять приглашениями';end if;
 delete from public.community_invites where community_id=p_community_id;
 get diagnostics v_revoked=row_count;
 if v_revoked>0 then insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_revoke','');end if;
 return v_revoked>0;
end $$;

revoke all on function public.list_community_custom_roles(uuid),public.list_my_communities(),public.create_community_invite(uuid),public.revoke_community_invites(uuid) from public,anon;
grant execute on function public.list_community_custom_roles(uuid),public.list_my_communities(),public.create_community_invite(uuid),public.revoke_community_invites(uuid) to authenticated;
commit;
