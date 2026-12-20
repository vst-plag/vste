-- Условное редактирование не перезаписывает изменения с другой вкладки/устройства.
begin;
create or replace function public.edit_message_if_unchanged(p_message_id uuid,p_content text,p_expected_content text,p_expected_edited_at timestamptz) returns boolean language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or p_message_id is null or p_content is null or p_expected_content is null or char_length(trim(p_content)) not between 1 and 4000 then raise exception 'Введите сообщение длиной до 4000 символов';end if;
 update public.messages set content=trim(p_content),edited_at=clock_timestamp()
 where id=p_message_id and sender_id=auth.uid() and public.can_send_message(room_id)
   and content=p_expected_content and edited_at is not distinct from p_expected_edited_at;
 return found;
end $$;
revoke all on function public.edit_message_if_unchanged(uuid,text,text,timestamptz) from public,anon,authenticated;
grant execute on function public.edit_message_if_unchanged(uuid,text,text,timestamptz) to authenticated;
commit;
