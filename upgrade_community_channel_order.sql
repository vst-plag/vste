-- Порядок текстовых и голосовых каналов в пределах категории или списка без категории.
begin;
alter table public.community_channels add column if not exists sort_order bigint;
alter table public.community_voice_channels add column if not exists sort_order bigint;
with ordered as (select room_id,row_number() over(partition by community_id,category_id order by coalesce(sort_order,9223372036854775807),created_at,room_id) n from public.community_channels)
update public.community_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is null;
with ordered as (select room_id,row_number() over(partition by community_id,category_id order by coalesce(sort_order,9223372036854775807),created_at,room_id) n from public.community_voice_channels)
update public.community_voice_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is null;
alter table public.community_channels alter column sort_order set not null;
alter table public.community_voice_channels alter column sort_order set not null;
create index if not exists community_text_order_idx on public.community_channels(community_id,category_id,sort_order,created_at,room_id);
create index if not exists community_voice_order_idx on public.community_voice_channels(community_id,category_id,sort_order,created_at,room_id);
create or replace function public.assign_community_channel_order() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.sort_order is null then
  perform 1 from public.communities where id=new.community_id for update;
  if tg_table_name='community_channels' then
   select coalesce(max(sort_order),0)+1 into new.sort_order from public.community_channels where community_id=new.community_id and category_id is not distinct from new.category_id;
  else
   select coalesce(max(sort_order),0)+1 into new.sort_order from public.community_voice_channels where community_id=new.community_id and category_id is not distinct from new.category_id;
  end if;
 end if;
 return new;
end $$;
revoke all on function public.assign_community_channel_order() from public,anon,authenticated;
drop trigger if exists assign_community_channel_order on public.community_channels;
create trigger assign_community_channel_order before insert on public.community_channels for each row execute function public.assign_community_channel_order();
drop trigger if exists assign_community_voice_order on public.community_voice_channels;
create trigger assign_community_voice_order before insert on public.community_voice_channels for each row execute function public.assign_community_channel_order();

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'can_manage_channels',public.community_channel_manager(c.id,auth.uid()),'can_manage_invites',public.community_invite_manager(c.id,auth.uid()),'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.sort_order,cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.sort_order,vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name) order by g.sort_order,g.created_at,g.id) from public.community_categories g where g.community_id=c.id),'[]'::jsonb),
 'channel_categories',coalesce((select jsonb_object_agg(k.room_id::text,k.category_id) from (select room_id,category_id from public.community_channels where community_id=c.id and category_id is not null union all select room_id,category_id from public.community_voice_channels where community_id=c.id and category_id is not null) k),'{}'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;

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
  if v_kind='text' then update public.community_channels set category_id=p_category_id,sort_order=(select coalesce(max(x.sort_order),0)+1 from public.community_channels x where x.community_id=p_community_id and x.category_id is not distinct from p_category_id) where community_id=p_community_id and room_id=p_room_id;else update public.community_voice_channels set category_id=p_category_id,sort_order=(select coalesce(max(x.sort_order),0)+1 from public.community_voice_channels x where x.community_id=p_community_id and x.category_id is not distinct from p_category_id) where community_id=p_community_id and room_id=p_room_id;end if;
  select name into v_room from public.rooms where id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'category_move',coalesce(v_room,'') || ' — ' || coalesce(v_category,'без категории'));
 end if;
end $$;
create or replace function public.reorder_community_channel(p_community_id uuid,p_room_id uuid,p_direction integer) returns boolean language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_category uuid;v_index bigint;v_other uuid;v_kind text;v_name text;
begin
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if auth.uid() is null or v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 if p_direction is null or p_direction not in (-1,1) then raise exception 'Недопустимое направление';end if;
 select category_id into v_category from public.community_channels where community_id=p_community_id and room_id=p_room_id for update;
 if found then v_kind:='text';else select category_id into v_category from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id for update;if found then v_kind:='voice';end if;end if;
 if v_kind is null then raise exception 'Канал не найден в этом сообществе';end if;
 if v_kind='text' then
  with ordered as (select room_id,row_number() over(order by sort_order,created_at,room_id) n from public.community_channels where community_id=p_community_id and category_id is not distinct from v_category)
  update public.community_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is distinct from ordered.n;
  select sort_order into v_index from public.community_channels where community_id=p_community_id and room_id=p_room_id;
  select room_id into v_other from public.community_channels where community_id=p_community_id and category_id is not distinct from v_category and sort_order=v_index+p_direction;
  if v_other is null then return false;end if;
  update public.community_channels set sort_order=case when room_id=p_room_id then v_index+p_direction else v_index end where community_id=p_community_id and room_id in (p_room_id,v_other);
 else
  with ordered as (select room_id,row_number() over(order by sort_order,created_at,room_id) n from public.community_voice_channels where community_id=p_community_id and category_id is not distinct from v_category)
  update public.community_voice_channels x set sort_order=ordered.n from ordered where x.room_id=ordered.room_id and x.sort_order is distinct from ordered.n;
  select sort_order into v_index from public.community_voice_channels where community_id=p_community_id and room_id=p_room_id;
  select room_id into v_other from public.community_voice_channels where community_id=p_community_id and category_id is not distinct from v_category and sort_order=v_index+p_direction;
  if v_other is null then return false;end if;
  update public.community_voice_channels set sort_order=case when room_id=p_room_id then v_index+p_direction else v_index end where community_id=p_community_id and room_id in (p_room_id,v_other);
 end if;
 select name into v_name from public.rooms where id=p_room_id;
 insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),case when v_kind='text' then 'text_edit' else 'voice_edit' end,coalesce(v_name,'') || case when p_direction=-1 then ' — выше' else ' — ниже' end);
 return true;
end $$;
revoke all on function public.list_my_communities(),public.set_community_channel_category(uuid,uuid,uuid),public.reorder_community_channel(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.list_my_communities(),public.set_community_channel_category(uuid,uuid,uuid),public.reorder_community_channel(uuid,uuid,integer) to authenticated;
commit;
