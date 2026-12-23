-- Явная отметка текущего состояния чата или текстовых каналов сообщества.
begin;
create or replace function public.mark_room_latest_read(p_room_id uuid) returns integer language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
 if auth.uid() is null or p_room_id is null then raise exception 'Требуется авторизация и чат';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found or exists(select 1 from public.community_voice_channels where room_id=p_room_id) then raise exception 'Чат недоступен';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id,include_cursor)
 select p_room_id,auth.uid(),m.created_at,m.id,false from public.messages m where m.room_id=p_room_id order by m.created_at desc,m.id desc limit 1
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=false
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id)
    or ((excluded.last_created_at,excluded.last_message_id)=(room_read_positions.last_created_at,room_read_positions.last_message_id) and room_read_positions.include_cursor);
 get diagnostics v_count=row_count;return v_count;
end $$;
create or replace function public.mark_community_read(p_community_id uuid) returns integer language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
 if auth.uid() is null or p_community_id is null then raise exception 'Требуется авторизация и сообщество';end if;
 perform 1 from public.community_members where community_id=p_community_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Сообщество недоступно';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id,include_cursor)
 select cc.room_id,auth.uid(),m.created_at,m.id,false from public.community_channels cc
 join public.room_members rm on rm.room_id=cc.room_id and rm.user_id=auth.uid()
 cross join lateral (select id,created_at from public.messages where room_id=cc.room_id order by created_at desc,id desc limit 1) m
 where cc.community_id=p_community_id order by cc.room_id
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=false
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id)
    or ((excluded.last_created_at,excluded.last_message_id)=(room_read_positions.last_created_at,room_read_positions.last_message_id) and room_read_positions.include_cursor);
 get diagnostics v_count=row_count;return v_count;
end $$;
revoke all on function public.mark_room_latest_read(uuid),public.mark_community_read(uuid) from public,anon,authenticated;
grant execute on function public.mark_room_latest_read(uuid),public.mark_community_read(uuid) to authenticated;
commit;
