-- Категории группируют текстовые и голосовые каналы, не изменяя доступ и не удаляя сообщения.
begin;
create table if not exists public.community_categories (
 id uuid primary key default gen_random_uuid(),
 community_id uuid not null references public.communities(id) on delete cascade,
 name text not null check(char_length(trim(name)) between 1 and 80),
 created_at timestamptz not null default now(),
 unique(community_id,id)
);
-- Порядок существующих категорий переносится без потери их прежнего порядка.
alter table public.community_categories add column if not exists sort_order bigint;
with ordered as (select id,row_number() over(partition by community_id order by coalesce(sort_order,9223372036854775807),created_at,id) n from public.community_categories)
update public.community_categories g set sort_order=ordered.n from ordered where g.id=ordered.id and g.sort_order is null;
alter table public.community_categories alter column sort_order set default 0;
alter table public.community_categories alter column sort_order set not null;
create index if not exists community_categories_order_idx on public.community_categories(community_id,created_at,id);
create index if not exists community_categories_sort_idx on public.community_categories(community_id,sort_order,created_at,id);
alter table public.community_categories enable row level security;
revoke all on public.community_categories from public,anon,authenticated;
alter table public.community_channels add column if not exists category_id uuid;
alter table public.community_voice_channels add column if not exists category_id uuid;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.community_channels'::regclass and conname='community_text_category_fk') then
  alter table public.community_channels add constraint community_text_category_fk foreign key(community_id,category_id) references public.community_categories(community_id,id) deferrable initially deferred;
 end if;
 if not exists(select 1 from pg_constraint where conrelid='public.community_voice_channels'::regclass and conname='community_voice_category_fk') then
  alter table public.community_voice_channels add constraint community_voice_category_fk foreign key(community_id,category_id) references public.community_categories(community_id,id) deferrable initially deferred;
 end if;
end $$;
alter table public.community_moderation_log drop constraint if exists community_moderation_log_action_check;
alter table public.community_moderation_log add constraint community_moderation_log_action_check check(action in ('ban','unban','member_join','member_leave','admin_grant','admin_revoke','role_create','role_delete','role_edit','role_permissions','role_assign','role_unassign','text_create','text_delete','text_edit','voice_create','voice_delete','voice_edit','invite_create','invite_revoke','settings_update','category_create','category_edit','category_delete','category_move','pin_add','pin_remove','message_delete','timeout_set','timeout_remove'));
create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.create_community_category(p_community_id uuid,p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_id uuid;v_name text:=trim(p_name);
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if (select count(*) from public.community_categories where community_id=p_community_id)>=50 then raise exception 'Не более 50 категорий';end if;
 insert into public.community_categories(community_id,name,sort_order) select p_community_id,v_name,coalesce(max(sort_order),0)+1 from public.community_categories where community_id=p_community_id returning id into v_id;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_create',v_name);
 return v_id;
end $$;
create or replace function public.reorder_community_category(p_community_id uuid,p_category_id uuid,p_direction integer) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_index bigint;v_other uuid;v_name text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_direction is null or p_direction not in (-1,1) then raise exception 'Недопустимое направление';end if;
 if not exists(select 1 from public.community_categories where community_id=p_community_id and id=p_category_id) then raise exception 'Категория не найдена';end if;
 -- Нормализуем позиции внутри блокировки сообщества, чтобы старые или равные значения не мешали перестановке.
 with ordered as (select id,row_number() over(order by sort_order,created_at,id) n from public.community_categories where community_id=p_community_id)
 update public.community_categories g set sort_order=ordered.n from ordered where g.id=ordered.id and g.sort_order is distinct from ordered.n;
 select sort_order,name into v_index,v_name from public.community_categories where community_id=p_community_id and id=p_category_id;
 select id into v_other from public.community_categories where community_id=p_community_id and sort_order=v_index+p_direction;
 if v_other is null then return false;end if;
 update public.community_categories set sort_order=case when id=p_category_id then v_index+p_direction else v_index end where community_id=p_community_id and id in (p_category_id,v_other);
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_edit',v_name || case when p_direction=-1 then ' — выше' else ' — ниже' end);
 return true;
end $$;
create or replace function public.rename_community_category(p_community_id uuid,p_category_id uuid,p_name text) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text:=trim(p_name);v_old text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 select name into v_old from public.community_categories where community_id=p_community_id and id=p_category_id for update;
 if not found then raise exception 'Категория не найдена';end if;
 if v_old is distinct from v_name then update public.community_categories set name=v_name where community_id=p_community_id and id=p_category_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_edit',v_name);end if;
end $$;
create or replace function public.delete_community_category(p_community_id uuid,p_category_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 select name into v_name from public.community_categories where community_id=p_community_id and id=p_category_id for update;
 if not found then raise exception 'Категория не найдена';end if;
 update public.community_channels set category_id=null where community_id=p_community_id and category_id=p_category_id;
 update public.community_voice_channels set category_id=null where community_id=p_community_id and category_id=p_category_id;
 delete from public.community_categories where community_id=p_community_id and id=p_category_id;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_delete',v_name);
end $$;
create or replace function public.set_community_channel_category(p_community_id uuid,p_room_id uuid,p_category_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old uuid;v_category text;v_room text;v_kind text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_category_id is not null then select name into v_category from public.community_categories where id=p_category_id and community_id=p_community_id; if not found then raise exception 'Категория не найдена в этом сообществе';end if;end if;
 select category_id into v_old from public.community_channels where community_id=p_community_id and room_id=p_room_id for update;
 if found then v_kind:='text';else select category_id into v_old from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id for update; if found then v_kind:='voice';end if;end if;
 if v_kind is null then raise exception 'Канал не найден в этом сообществе';end if;
 if v_old is distinct from p_category_id then
  if v_kind='text' then update public.community_channels set category_id=p_category_id where community_id=p_community_id and room_id=p_room_id;else update public.community_voice_channels set category_id=p_category_id where community_id=p_community_id and room_id=p_room_id;end if;
  select name into v_room from public.rooms where id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_move',coalesce(v_room,'') || ' — ' || coalesce(v_category,'без категории'));
 end if;
end $$;
revoke all on function public.list_my_communities(),public.create_community_category(uuid,text),public.reorder_community_category(uuid,uuid,integer),public.rename_community_category(uuid,uuid,text),public.delete_community_category(uuid,uuid),public.set_community_channel_category(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.list_my_communities(),public.create_community_category(uuid,text),public.reorder_community_category(uuid,uuid,integer),public.rename_community_category(uuid,uuid,text),public.delete_community_category(uuid,uuid),public.set_community_channel_category(uuid,uuid,uuid) to authenticated;
commit;
