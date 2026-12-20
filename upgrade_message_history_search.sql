-- Поиск по всей доступной истории конкретного чата без выгрузки всей переписки.
begin;
create or replace function public.search_room_messages(p_room_id uuid,p_query text,p_before_created_at timestamptz default null,p_before_id uuid default null) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_query text:=trim(p_query);v_result jsonb;
begin
 if auth.uid() is null or p_room_id is null or not public.is_room_member(p_room_id) then raise exception 'Чат недоступен';end if;
 if v_query is null or char_length(v_query) not between 2 and 100 then raise exception 'Поисковый запрос должен содержать от 2 до 100 символов';end if;
 if (p_before_created_at is null) <> (p_before_id is null) then raise exception 'Неверная страница поиска';end if;
 with matches as (
  select m.id,m.sender_id,m.content,m.file_name,m.created_at,p.nickname
  from public.messages m left join public.profiles p on p.id=m.sender_id
  where m.room_id=p_room_id and (p_before_created_at is null or (m.created_at,m.id)<(p_before_created_at,p_before_id))
   and (position(lower(v_query) in lower(coalesce(m.content,'')))>0 or position(lower(v_query) in lower(coalesce(m.file_name,'')))>0 or position(lower(v_query) in lower(coalesce(p.nickname,'')))>0)
  order by m.created_at desc,m.id desc limit 51
 ), numbered as (select *,row_number() over(order by created_at desc,id desc) n from matches)
 select jsonb_build_object('items',coalesce(jsonb_agg(jsonb_build_object('id',id,'sender_id',sender_id,'author',nickname,'content',(case when position(lower(v_query) in lower(content))>201 then '…' else '' end) || substring(content from greatest(1,position(lower(v_query) in lower(content))-200) for 1000) || (case when char_length(content)>greatest(1,position(lower(v_query) in lower(content))-200)+999 then '…' else '' end),'file_name',file_name,'created_at',created_at) order by created_at desc,id desc) filter(where n<=50),'[]'::jsonb),'has_more',count(*)>50) into v_result from numbered;
 return v_result;
end $$;
revoke all on function public.search_room_messages(uuid,text,timestamptz,uuid) from public,anon,authenticated;
grant execute on function public.search_room_messages(uuid,text,timestamptz,uuid) to authenticated;
commit;
