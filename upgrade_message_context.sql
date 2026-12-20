-- Ограниченный просмотр сообщений вокруг найденного результата без загрузки всей истории.
begin;
create or replace function public.get_room_message_context(p_room_id uuid,p_message_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_created_at timestamptz;v_result jsonb;
begin
 if auth.uid() is null or p_room_id is null or not public.is_room_member(p_room_id) then raise exception 'Чат недоступен';end if;
 select created_at into v_created_at from public.messages where room_id=p_room_id and id=p_message_id;
 if not found then raise exception 'Сообщение не найдено в этом чате';end if;
 with before_messages as (select m.* from public.messages m where m.room_id=p_room_id and (m.created_at,m.id)<(v_created_at,p_message_id) order by m.created_at desc,m.id desc limit 10),
 after_messages as (select m.* from public.messages m where m.room_id=p_room_id and (m.created_at,m.id)>(v_created_at,p_message_id) order by m.created_at,m.id limit 10),
 nearby as (select * from before_messages union all select * from public.messages where room_id=p_room_id and id=p_message_id union all select * from after_messages)
 select coalesce(jsonb_agg(jsonb_build_object('id',n.id,'author',p.nickname,'content',n.content,'file_name',n.file_name,'created_at',n.created_at,'edited_at',n.edited_at) order by n.created_at,n.id),'[]'::jsonb) into v_result from nearby n left join public.profiles p on p.id=n.sender_id;
 return v_result;
end $$;
revoke all on function public.get_room_message_context(uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_room_message_context(uuid,uuid) to authenticated;
commit;
