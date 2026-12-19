-- Выполните в SQL Editor существующего проекта после supabase.sql.
-- Функция не удаляет пользователей, сообщения или комнаты.
create or replace function public.add_channel_members(p_room_id uuid, p_members uuid[])
returns integer
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_members uuid[];
  v_existing integer;
  v_new integer;
  v_added integer;
begin
  if v_uid is null then raise exception 'Требуется авторизация'; end if;
  -- Блокируем строку, чтобы параллельные приглашения не превысили лимит.
  perform 1 from public.rooms
    where id = p_room_id and type = 'channel' and created_by = v_uid
    for update;
  if not found then raise exception 'Добавлять участников может только создатель канала'; end if;

  select coalesce(array_agg(distinct x), array[]::uuid[]) into v_members
    from unnest(coalesce(p_members, array[]::uuid[])) x
    where x is not null and x <> v_uid;
  if cardinality(v_members) = 0 then raise exception 'Выберите пользователей'; end if;
  if cardinality(v_members) > 100 then raise exception 'За один раз можно пригласить не более 100 пользователей'; end if;
  if exists (select 1 from unnest(v_members) x
    where not exists (select 1 from public.profiles where id = x)) then
    raise exception 'Пользователь не найден';
  end if;
  select count(*) into v_existing from public.room_members where room_id = p_room_id;
  select count(*) into v_new from unnest(v_members) x
    where not exists (select 1 from public.room_members where room_id = p_room_id and user_id = x);
  if v_existing + v_new > 101 then raise exception 'В канале может быть не более 101 участника, включая создателя'; end if;
  insert into public.room_members (room_id, user_id)
    select p_room_id, x from unnest(v_members) x
    on conflict (room_id, user_id) do nothing;
  get diagnostics v_added = row_count;
  return v_added;
end;
$$;
revoke all on function public.add_channel_members(uuid, uuid[]) from public, anon;
grant execute on function public.add_channel_members(uuid, uuid[]) to authenticated;
