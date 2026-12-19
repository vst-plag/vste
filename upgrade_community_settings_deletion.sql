-- Выполните после upgrade_communities.sql. Данные не удаляются при установке.
begin;
alter table public.communities add column if not exists description text not null default '';
alter table public.communities add column if not exists avatar_path text;
alter table public.communities drop constraint if exists communities_description_length;
alter table public.communities add constraint communities_description_length check (char_length(description) <= 500);
alter table public.communities drop constraint if exists communities_avatar_path_check;
alter table public.communities add constraint communities_avatar_path_check check (avatar_path is null or avatar_path ~ ('^' || owner_id::text || '/[0-9a-f-]+$'));

create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,
    'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
  from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.update_community_settings(p_community_id uuid,p_name text,p_description text,p_avatar_path text) returns void
language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
  if p_description is null or char_length(p_description)>500 then raise exception 'Описание не должно превышать 500 символов'; end if;
  if p_avatar_path is not null and (p_avatar_path !~ ('^' || auth.uid()::text || '/[0-9a-f-]+$') or not exists(select 1 from storage.objects where bucket_id='profile-avatars' and name=p_avatar_path)) then raise exception 'Иконка не найдена'; end if;
  update public.communities set name=trim(p_name),description=trim(p_description),avatar_path=p_avatar_path where id=p_community_id and owner_id=auth.uid();
  if not found then raise exception 'Изменять сообщество может только владелец'; end if;
end $$;
-- Личный чат может удалить любой его участник; группу — только создатель.
create or replace function public.delete_conversation(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_type text; v_owner uuid;
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  select type,created_by into v_type,v_owner from public.rooms where id=p_room_id for update;
  if not found or v_type not in ('direct','group') or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Чат не найден или нет доступа'; end if;
  if v_type='group' and v_owner<>auth.uid() then raise exception 'Удалить группу может только её создатель'; end if;
  delete from public.rooms where id=p_room_id;
end $$;
create or replace function public.delete_community_channel(p_room_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_community uuid; v_owner uuid;
begin
  select cc.community_id into v_community from public.community_channels cc where cc.room_id=p_room_id;
  if v_community is null then raise exception 'Канал не найден'; end if;
  select owner_id into v_owner from public.communities where id=v_community for update;
  if v_owner is distinct from auth.uid() or auth.uid() is null then raise exception 'Удалить канал может только владелец сообщества'; end if;
  delete from public.rooms where id=p_room_id and exists(select 1 from public.community_channels where community_id=v_community and room_id=p_room_id);
  if not found then raise exception 'Канал не найден'; end if;
end $$;
create or replace function public.delete_community(p_community_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or v_owner is distinct from auth.uid() or auth.uid() is null then raise exception 'Удалить сообщество может только владелец'; end if;
  delete from public.rooms where id in (select room_id from public.community_channels where community_id=p_community_id);
  delete from public.communities where id=p_community_id;
end $$;
revoke all on function public.update_community_settings(uuid,text,text,text), public.delete_conversation(uuid), public.delete_community_channel(uuid), public.delete_community(uuid) from public,anon;
grant execute on function public.update_community_settings(uuid,text,text,text), public.delete_conversation(uuid), public.delete_community_channel(uuid), public.delete_community(uuid) to authenticated;
commit;
