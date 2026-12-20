-- Участник может покинуть сообщество; сообщения при этом сохраняются.
begin;
create or replace function public.leave_community(p_community_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid(); v_owner uuid;
begin
 if v_uid is null then raise exception 'Требуется авторизация'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=v_uid) then raise exception 'Сообщество недоступно'; end if;
 if v_owner=v_uid then raise exception 'Владелец не может покинуть своё сообщество'; end if;
 delete from public.voice_sessions where user_id=v_uid and room_id in (select room_id from public.community_voice_channels where community_id=p_community_id);
 delete from public.room_members where user_id=v_uid and room_id in (select room_id from public.community_channels where community_id=p_community_id union select room_id from public.community_voice_channels where community_id=p_community_id);
 delete from public.community_members where community_id=p_community_id and user_id=v_uid;
end $$;
revoke all on function public.leave_community(uuid) from public,anon;
grant execute on function public.leave_community(uuid) to authenticated;
commit;
