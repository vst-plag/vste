-- Отзыв активного приглашения без создания новой ссылки.
begin;
create or replace function public.create_community_invite(p_community_id uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_token uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Создавать приглашения может только владелец';end if;
 delete from public.community_invites where community_id=p_community_id;
 insert into public.community_invites(community_id,expires_at) values(p_community_id,now()+interval '7 days') returning token into v_token;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_create','');
 return v_token;
end $$;
create or replace function public.revoke_community_invites(p_community_id uuid) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_revoked integer;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Отзывать приглашения может только владелец';end if;
 delete from public.community_invites where community_id=p_community_id;
 get diagnostics v_revoked=row_count;
 if v_revoked>0 then insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_revoke','');end if;
 return v_revoked>0;
end $$;
revoke all on function public.create_community_invite(uuid),public.revoke_community_invites(uuid) from public,anon,authenticated;
grant execute on function public.create_community_invite(uuid),public.revoke_community_invites(uuid) to authenticated;
commit;
