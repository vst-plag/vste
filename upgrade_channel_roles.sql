-- Выполните в Supabase SQL Editor после основной схемы и upgrade_channel_members.sql.
-- Существующие участники сохраняются и получают роль member.
alter table public.room_members add column if not exists role text not null default 'member';
alter table public.room_members drop constraint if exists room_members_role_check;
alter table public.room_members add constraint room_members_role_check check (role in ('member', 'admin'));

-- Политика сообщений и политика загрузки файлов уже используют эту функцию.
create or replace function public.can_send_message(p_room_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.rooms r
    join public.room_members m on m.room_id = r.id
    where r.id = p_room_id and m.user_id = auth.uid()
      and (r.type <> 'channel' or r.created_by = auth.uid() or m.role = 'admin')
  );
$$;

-- Только создатель может назначать и снимать администраторов.
create or replace function public.set_channel_admin(p_room_id uuid, p_user_id uuid, p_is_admin boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  perform 1 from public.rooms where id = p_room_id and type = 'channel' and created_by = v_uid for update;
  if not found then raise exception 'Назначать администраторов может только создатель канала'; end if;
  if p_user_id is null or p_user_id = v_uid or p_is_admin is null then raise exception 'Неверный участник или роль'; end if;
  update public.room_members set role = case when p_is_admin then 'admin' else 'member' end
    where room_id = p_room_id and user_id = p_user_id;
  if not found then raise exception 'Участник не найден'; end if;
end;
$$;

-- Создатель удаляет любого, кроме себя; администратор — только обычных участников.
create or replace function public.remove_channel_member(p_room_id uuid, p_user_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_owner uuid; v_actor_role text; v_target_role text;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  select created_by into v_owner from public.rooms where id = p_room_id and type = 'channel' for update;
  if not found then raise exception 'Канал не найден'; end if;
  select role into v_actor_role from public.room_members where room_id = p_room_id and user_id = v_uid;
  if v_actor_role is null or (v_uid <> v_owner and v_actor_role <> 'admin') then
    raise exception 'Недостаточно прав для удаления участников';
  end if;
  if p_user_id is null or p_user_id = v_owner or p_user_id = v_uid then raise exception 'Нельзя удалить создателя или самого себя'; end if;
  select role into v_target_role from public.room_members where room_id = p_room_id and user_id = p_user_id;
  if v_target_role is null then raise exception 'Участник не найден'; end if;
  if v_uid <> v_owner and v_target_role = 'admin' then raise exception 'Администратор не может удалить другого администратора'; end if;
  delete from public.room_members where room_id = p_room_id and user_id = p_user_id;
end;
$$;
revoke all on function public.set_channel_admin(uuid, uuid, boolean) from public, anon;
revoke all on function public.remove_channel_member(uuid, uuid) from public, anon;
grant execute on function public.set_channel_admin(uuid, uuid, boolean) to authenticated;
grant execute on function public.remove_channel_member(uuid, uuid) to authenticated;
