-- Пользовательские роли-метки. Права участников не изменяются.
begin;
create table if not exists public.community_custom_roles (
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id) on delete cascade,
 name text not null check (char_length(trim(name)) between 1 and 32),
 color text not null check (color ~ '^#[0-9a-fA-F]{6}$'),
 created_at timestamptz not null default now(),
 unique(community_id,id)
);
create unique index if not exists community_custom_roles_name_unique on public.community_custom_roles (community_id,lower(name));
create table if not exists public.community_role_assignments (
 community_id uuid not null,
 role_id uuid not null,
 user_id uuid not null,
 primary key(role_id,user_id),
 foreign key(community_id,role_id) references public.community_custom_roles(community_id,id) on delete cascade,
 foreign key(community_id,user_id) references public.community_members(community_id,user_id) on delete cascade
);
alter table public.community_custom_roles enable row level security;
alter table public.community_role_assignments enable row level security;
revoke all on public.community_custom_roles,public.community_role_assignments from public,anon,authenticated;
create or replace function public.list_community_custom_roles(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return jsonb_build_object('roles',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'color',r.color) order by r.created_at,r.id) from public.community_custom_roles r where r.community_id=p_community_id),'[]'::jsonb),'assignments',coalesce((select jsonb_agg(jsonb_build_object('role_id',a.role_id,'user_id',a.user_id)) from public.community_role_assignments a where a.community_id=p_community_id),'[]'::jsonb));
end $$;
create or replace function public.create_community_custom_role(p_community_id uuid,p_name text,p_color text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_id uuid; v_name text:=trim(p_name);
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Управлять ролями может только владелец'; end if;
 if v_name is null or char_length(v_name) not between 1 and 32 or p_color is null or p_color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Проверьте название и цвет роли'; end if;
 if (select count(*) from public.community_custom_roles where community_id=p_community_id)>=25 then raise exception 'Не более 25 пользовательских ролей'; end if;
 insert into public.community_custom_roles(community_id,name,color) values(p_community_id,v_name,lower(p_color)) returning id into v_id; return v_id;
end $$;
create or replace function public.delete_community_custom_role(p_community_id uuid,p_role_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Управлять ролями может только владелец'; end if;
 delete from public.community_custom_roles where community_id=p_community_id and id=p_role_id;
 if not found then raise exception 'Роль не найдена'; end if;
end $$;
create or replace function public.set_community_custom_role(p_community_id uuid,p_role_id uuid,p_user_id uuid,p_assigned boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is distinct from auth.uid() then raise exception 'Управлять ролями может только владелец'; end if;
 if p_assigned is null or not exists(select 1 from public.community_custom_roles where community_id=p_community_id and id=p_role_id) or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=p_user_id) then raise exception 'Роль или участник не найдены'; end if;
 if p_assigned then
  if (select count(*) from public.community_role_assignments where community_id=p_community_id and user_id=p_user_id)>=10 and not exists(select 1 from public.community_role_assignments where role_id=p_role_id and user_id=p_user_id) then raise exception 'Не более 10 ролей на участника'; end if;
  insert into public.community_role_assignments(community_id,role_id,user_id) values(p_community_id,p_role_id,p_user_id) on conflict do nothing;
 else delete from public.community_role_assignments where community_id=p_community_id and role_id=p_role_id and user_id=p_user_id; end if;
end $$;
revoke all on function public.list_community_custom_roles(uuid),public.create_community_custom_role(uuid,text,text),public.delete_community_custom_role(uuid,uuid),public.set_community_custom_role(uuid,uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.list_community_custom_roles(uuid),public.create_community_custom_role(uuid,text,text),public.delete_community_custom_role(uuid,uuid),public.set_community_custom_role(uuid,uuid,uuid,boolean) to authenticated;
commit;
