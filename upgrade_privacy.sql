-- Блокировка личного контакта. Общие группы и сообщества не ограничиваются.
begin;
create or replace function public.block_user(p_target uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid();
begin
  if v_uid is null or p_target is null or p_target=v_uid or not exists(select 1 from public.profiles where id=p_target) then raise exception 'Пользователь недоступен'; end if;
  perform pg_advisory_xact_lock(hashtextextended(least(v_uid,p_target)::text || greatest(v_uid,p_target)::text,0));
  insert into public.user_blocks(blocker_id,blocked_id) values(v_uid,p_target) on conflict do nothing;
  delete from public.friendships where user_low=least(v_uid,p_target) and user_high=greatest(v_uid,p_target);
  delete from public.friendship_events where recipient_id in (v_uid,p_target) and created_at < now()-interval '7 days';
  insert into public.friendship_events(recipient_id) values(v_uid),(p_target);
end $$;
create or replace function public.unblock_user(p_target uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_uid uuid:=auth.uid();
begin
  if v_uid is null or p_target is null or p_target=v_uid then raise exception 'Пользователь недоступен'; end if;
  perform pg_advisory_xact_lock(hashtextextended(least(v_uid,p_target)::text || greatest(v_uid,p_target)::text,0));
  delete from public.user_blocks where blocker_id=v_uid and blocked_id=p_target;
  if not found then raise exception 'Блокировка не найдена'; end if;
  delete from public.friendship_events where recipient_id in (v_uid,p_target) and created_at < now()-interval '7 days';
  insert into public.friendship_events(recipient_id) values(v_uid),(p_target);
end $$;
create or replace function public.list_my_blocks() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'nickname',p.nickname,'username',p.username,'avatar_path',p.avatar_path,'avatar_color',p.avatar_color) order by b.created_at desc),'[]'::jsonb)
  from public.user_blocks b join public.profiles p on p.id=b.blocked_id where auth.uid() is not null and b.blocker_id=auth.uid();
$$;
-- Доступен только членам комнаты и не раскрывает, кто именно инициировал блокировку.
create or replace function public.direct_contact_allowed(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.rooms r join public.room_members me on me.room_id=r.id and me.user_id=auth.uid()
    where r.id=p_room_id and (r.type<>'direct' or not exists(select 1 from public.room_members other where other.room_id=r.id and other.user_id<>auth.uid() and public.has_block(auth.uid(),other.user_id))));
$$;
create or replace function public.can_send_message(p_room_id uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.rooms r join public.room_members m on m.room_id=r.id where r.id=p_room_id and m.user_id=auth.uid()
    and (r.type <> 'direct' or public.direct_contact_allowed(r.id))
    and (r.type <> 'channel' or r.created_by=auth.uid() or m.role='admin' or exists(select 1 from public.community_channels cc join public.community_members cm on cm.community_id=cc.community_id where cc.room_id=r.id and cm.user_id=auth.uid())));
$$;
revoke all on function public.block_user(uuid),public.unblock_user(uuid),public.list_my_blocks(),public.direct_contact_allowed(uuid) from public,anon;
grant execute on function public.block_user(uuid),public.unblock_user(uuid),public.list_my_blocks(),public.direct_contact_allowed(uuid) to authenticated;
-- Сохраняем все существующие ограничения групповых и голосовых вызовов.
drop policy if exists call_signals_send on public.call_signals;
create policy call_signals_send on public.call_signals for insert to authenticated with check (
 sender_id=auth.uid() and recipient_id<>auth.uid() and public.is_room_member(room_id)
 and exists(select 1 from public.room_members m where m.room_id=call_signals.room_id and m.user_id=recipient_id)
 and exists(select 1 from public.rooms r where r.id=call_signals.room_id and (
   (r.type='direct' and public.direct_contact_allowed(r.id) and call_signals.kind in ('offer','answer','ice','hangup','decline')) or
   (r.type='group' and not public.is_community_voice(r.id) and call_signals.kind in ('group_invite','group_join','group_presence','group_offer','group_answer','group_ice','group_leave','group_decline') and (select count(*) from public.room_members gm where gm.room_id=r.id) between 2 and 4)
   or (r.type='group' and call_signals.kind in ('group_join','group_presence','group_offer','group_answer','group_ice','group_leave') and public.voice_signal_allowed(r.id,recipient_id))
 )) and pg_column_size(payload)<65536
);
commit;
