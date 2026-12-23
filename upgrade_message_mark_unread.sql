-- Личный переход к непрочитанным с выбранного сообщения без изменения истории.
begin;
alter table public.room_read_positions add column if not exists include_cursor boolean not null default false;
create or replace function public.mark_room_read(p_room_id uuid,p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_time timestamptz;
begin
 if auth.uid() is null or p_room_id is null or p_message_id is null then raise exception 'Требуется авторизация и сообщение';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Чат недоступен';end if;
 select created_at into v_time from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id) values(p_room_id,auth.uid(),v_time,p_message_id)
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=false
 where (excluded.last_created_at,excluded.last_message_id)>(room_read_positions.last_created_at,room_read_positions.last_message_id)
    or ((excluded.last_created_at,excluded.last_message_id)=(room_read_positions.last_created_at,room_read_positions.last_message_id) and room_read_positions.include_cursor);
end $$;
create or replace function public.list_my_unread_counts() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('room_id',x.room_id,'count',x.n)),'[]'::jsonb)
 from (select rm.room_id,(select count(*) from (select 1 from public.messages m
   where m.room_id=rm.room_id and m.sender_id<>auth.uid()
     and (case when rp.last_created_at is null then m.created_at>=rm.joined_at when rp.include_cursor then (m.created_at,m.id)>=(rp.last_created_at,rp.last_message_id) else (m.created_at,m.id)>(rp.last_created_at,rp.last_message_id) end)
   order by m.created_at desc,m.id desc limit 100) recent) n
 from public.room_members rm left join public.room_read_positions rp on rp.room_id=rm.room_id and rp.user_id=rm.user_id
 where rm.user_id=auth.uid() and not exists(select 1 from public.community_voice_channels vc where vc.room_id=rm.room_id)) x where x.n>0;
$$;
create or replace function public.mark_room_unread(p_room_id uuid,p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_time timestamptz;
begin
 if auth.uid() is null or p_room_id is null or p_message_id is null then raise exception 'Требуется авторизация и сообщение';end if;
 perform 1 from public.room_members where room_id=p_room_id and user_id=auth.uid() for key share;
 if not found then raise exception 'Чат недоступен';end if;
 select created_at into v_time from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено';end if;
 insert into public.room_read_positions(room_id,user_id,last_created_at,last_message_id,include_cursor) values(p_room_id,auth.uid(),v_time,p_message_id,true)
 on conflict(room_id,user_id) do update set last_created_at=excluded.last_created_at,last_message_id=excluded.last_message_id,include_cursor=true;
end $$;
revoke all on function public.mark_room_unread(uuid,uuid),public.mark_room_read(uuid,uuid),public.list_my_unread_counts() from public,anon,authenticated;
grant execute on function public.mark_room_unread(uuid,uuid),public.mark_room_read(uuid,uuid),public.list_my_unread_counts() to authenticated;
commit;
