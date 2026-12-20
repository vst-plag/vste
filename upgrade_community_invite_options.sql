-- Настраиваемые приглашения без удаления существующих ссылок и участников.
begin;
alter table public.community_invites add column if not exists max_uses integer not null default 0;
alter table public.community_invites add column if not exists use_count integer not null default 0;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.community_invites'::regclass and conname='community_invites_uses_check') then
  alter table public.community_invites add constraint community_invites_uses_check check (max_uses in (0,1,5,10,25,50,100) and use_count>=0 and (max_uses=0 or use_count<=max_uses));
 end if;
end $$;
create or replace function public.create_community_invite_with_options(p_community_id uuid,p_duration_seconds integer,p_max_uses integer) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_token uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_invite_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять приглашениями';end if;
 if p_duration_seconds is null or p_duration_seconds not in (1800,3600,21600,43200,86400,604800) or p_max_uses is null or p_max_uses not in (0,1,5,10,25,50,100) then raise exception 'Неверные параметры приглашения';end if;
 delete from public.community_invites where community_id=p_community_id;
 insert into public.community_invites(community_id,expires_at,max_uses) values(p_community_id,now()+make_interval(secs=>p_duration_seconds),p_max_uses) returning token into v_token;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'invite_create','Срок ' || p_duration_seconds::text || ' сек.; лимит ' || case when p_max_uses=0 then 'без ограничений' else p_max_uses::text end);
 return v_token;
end $$;
create or replace function public.join_community_invite(p_token uuid) returns uuid language plpgsql security definer set search_path=public as $$
declare v_community uuid;
begin
 if auth.uid() is null then raise exception 'Для вступления войдите в аккаунт'; end if;
 select community_id into v_community from public.community_invites where token=p_token and expires_at>clock_timestamp();
 if v_community is null then raise exception 'Приглашение недействительно или истекло'; end if;
 perform 1 from public.communities where id=v_community for update;
 if not exists(select 1 from public.community_invites where token=p_token and community_id=v_community and expires_at>clock_timestamp() and (max_uses=0 or use_count<max_uses)) then raise exception 'Приглашение недействительно или истекло'; end if;
 if not exists(select 1 from public.community_members where community_id=v_community and user_id=auth.uid()) then
  if (select count(*) from public.community_members where community_id=v_community)>=101 then raise exception 'Сообщество заполнено'; end if;
  insert into public.community_members(community_id,user_id) values(v_community,auth.uid());
  insert into public.room_members(room_id,user_id) select room_id,auth.uid() from public.community_channels where community_id=v_community on conflict do nothing;
  update public.community_invites set use_count=use_count+1 where token=p_token;
 end if;
 return v_community;
end $$;
revoke all on function public.create_community_invite_with_options(uuid,integer,integer),public.join_community_invite(uuid) from public,anon,authenticated;
grant execute on function public.create_community_invite_with_options(uuid,integer,integer),public.join_community_invite(uuid) to authenticated;
commit;
