-- Выполните в SQL Editor после upgrade_calls_files.sql. Существующие звонки и данные сохраняются.
alter table public.call_signals drop constraint if exists call_signals_kind_check;
alter table public.call_signals add constraint call_signals_kind_check check (kind in (
  'offer', 'answer', 'ice', 'hangup', 'decline',
  'group_invite', 'group_join', 'group_presence', 'group_offer', 'group_answer',
  'group_ice', 'group_leave', 'group_decline'
));

-- Сигналы возможны только между участниками соответствующего личного чата или группы.
drop policy if exists call_signals_send on public.call_signals;
create policy call_signals_send on public.call_signals for insert to authenticated with check (
  sender_id = auth.uid() and recipient_id <> auth.uid() and public.is_room_member(room_id)
  and exists (
    select 1 from public.rooms r where r.id = call_signals.room_id and (
      (r.type = 'direct' and call_signals.kind in ('offer','answer','ice','hangup','decline'))
      or (r.type = 'group' and call_signals.kind in ('group_invite','group_join','group_presence','group_offer','group_answer','group_ice','group_leave','group_decline')
       and (select count(*) from public.room_members gm where gm.room_id = r.id) between 2 and 4)
    )
  )
  and exists (select 1 from public.room_members m where m.room_id = call_signals.room_id and m.user_id = recipient_id)
  and pg_column_size(payload) < 65536
);
