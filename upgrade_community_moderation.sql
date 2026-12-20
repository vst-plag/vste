-- Баны и журнал действий модерации. Существующие данные не удаляются.
begin;
create table if not exists public.community_bans (
 community_id uuid not null references public.communities(id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 actor_id uuid references public.profiles(id) on delete set null,
 reason text not null default '' check (char_length(reason)<=200),
 created_at timestamptz not null default now(),
 primary key(community_id,user_id)
);
create table if not exists public.community_moderation_log (
 id bigint generated always as identity primary key,
 community_id uuid not null references public.communities(id) on delete cascade,
 actor_id uuid references public.profiles(id) on delete set null,
 target_id uuid references public.profiles(id) on delete set null,
 action text not null check(action in ('ban','unban')),
 reason text not null default '', created_at timestamptz not null default now()
);
alter table public.community_bans enable row level security;
alter table public.community_moderation_log enable row level security;
revoke all on public.community_bans, public.community_moderation_log from public,anon,authenticated;
-- Проверка работает для всех способов вступления, включая старые приглашения и прямое добавление.
create or replace function public.check_community_ban() returns trigger language plpgsql security definer set search_path=public as $$
begin
 perform 1 from public.communities where id=new.community_id for update;
 if exists(select 1 from public.community_bans where community_id=new.community_id and user_id=new.user_id) then raise exception 'Доступ к сообществу запрещён'; end if;
 return new;
end $$;
drop trigger if exists community_ban_check on public.community_members;
create trigger community_ban_check before insert on public.community_members for each row execute function public.check_community_ban();
create or replace function public.moderate_community_ban(p_community_id uuid,p_user_id uuid,p_ban boolean,p_reason text default '') returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_actor_role text; v_target_role text; v_reason text:=trim(coalesce(p_reason,''));
begin
 if auth.uid() is null or p_user_id is null or p_ban is null or char_length(v_reason)>200 then raise exception 'Неверные параметры'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 select role into v_actor_role from public.community_members where community_id=p_community_id and user_id=auth.uid();
 if v_owner is null or v_actor_role is null or (v_owner<>auth.uid() and v_actor_role<>'admin') then raise exception 'Недостаточно прав'; end if;
 if p_user_id=v_owner or p_user_id=auth.uid() then raise exception 'Нельзя заблокировать этого участника'; end if;
 if p_ban then
  select role into v_target_role from public.community_members where community_id=p_community_id and user_id=p_user_id;
  if v_target_role is null or (v_owner<>auth.uid() and v_target_role='admin') then raise exception 'Нельзя заблокировать этого участника'; end if;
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
 if auth.uid() is null or not exists(select 1 from public.community_members m join public.communities c on c.id=m.community_id where m.community_id=p_community_id and m.user_id=auth.uid() and (m.role='admin' or c.owner_id=auth.uid())) then raise exception 'Недостаточно прав'; end if;
 return jsonb_build_object('bans',coalesce((select jsonb_agg(jsonb_build_object('id',b.user_id,'name',p.nickname,'reason',b.reason,'created_at',b.created_at) order by b.created_at desc) from public.community_bans b join public.profiles p on p.id=b.user_id where b.community_id=p_community_id),'[]'::jsonb), 'log',coalesce((select jsonb_agg(row_to_json(x) order by x.created_at desc,x.id desc) from (select l.id,l.action,l.reason,l.created_at,coalesce(a.nickname,'Удалённый пользователь') actor,coalesce(t.nickname,'Удалённый пользователь') target from public.community_moderation_log l left join public.profiles a on a.id=l.actor_id left join public.profiles t on t.id=l.target_id where l.community_id=p_community_id order by l.created_at desc,l.id desc limit 100) x),'[]'::jsonb));
end $$;
revoke all on function public.check_community_ban(),public.moderate_community_ban(uuid,uuid,boolean,text),public.list_community_moderation(uuid) from public,anon,authenticated;
grant execute on function public.moderate_community_ban(uuid,uuid,boolean,text),public.list_community_moderation(uuid) to authenticated;
commit;
