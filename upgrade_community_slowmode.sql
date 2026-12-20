-- Медленный режим текстовых каналов; сообщения и настройки существующих каналов сохраняются.
begin;
alter table public.community_channels add column if not exists slowmode_seconds integer not null default 0;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.community_channels'::regclass and conname='community_channels_slowmode_check') then
  alter table public.community_channels add constraint community_channels_slowmode_check check(slowmode_seconds in (0,5,10,15,30,60,120,300,600,900,1800,3600,7200,21600));
 end if;
end $$;
-- Отдельная запись не зависит от удаления сообщений или поддельного created_at.
create table if not exists public.community_slowmode_activity (
 room_id uuid not null references public.community_channels(room_id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 last_sent_at timestamptz not null,
 primary key(room_id,user_id)
);
alter table public.community_slowmode_activity enable row level security;
revoke all on public.community_slowmode_activity from public,anon,authenticated;
create or replace function public.enforce_community_slowmode() returns trigger language plpgsql security definer set search_path=public as $$
declare v_community uuid;v_seconds integer;v_last timestamptz;v_role text;
begin
 -- Авторизация отправки остаётся за RLS; не раскрываем сведения о чужом ограничении.
 if auth.uid() is null or auth.uid() is distinct from new.sender_id then return new;end if;
 select community_id,slowmode_seconds into v_community,v_seconds from public.community_channels where room_id=new.room_id for share;
 if v_community is null or v_seconds=0 or not public.can_send_message(new.room_id) then return new;end if;
 select role into v_role from public.community_members where community_id=v_community and user_id=auth.uid();
 if v_role='admin' or public.community_channel_manager(v_community,auth.uid()) or public.community_custom_moderator(v_community,auth.uid()) then return new;end if;
 insert into public.community_slowmode_activity(room_id,user_id,last_sent_at) values(new.room_id,auth.uid(),clock_timestamp())
 on conflict(room_id,user_id) do update set last_sent_at=clock_timestamp()
 where public.community_slowmode_activity.last_sent_at + make_interval(secs=>v_seconds) <= clock_timestamp()
 returning last_sent_at into v_last;
 if v_last is null then raise exception 'Медленный режим: подождите перед следующим сообщением';end if;
 return new;
end $$;
revoke all on function public.enforce_community_slowmode() from public,anon,authenticated;
drop trigger if exists enforce_community_slowmode on public.messages;
create trigger enforce_community_slowmode before insert on public.messages for each row execute function public.enforce_community_slowmode();
create or replace function public.list_community_channel_details(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',room_id,'topic',topic,'slowmode_seconds',slowmode_seconds) order by created_at,room_id) from public.community_channels where community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.update_community_channel_settings(p_community_id uuid,p_room_id uuid,p_name text,p_topic text,p_slowmode_seconds integer) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old_name text;v_old_topic text;v_old_slow integer;v_name text:=trim(p_name);v_topic text:=trim(p_topic);
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if v_topic is null or char_length(v_topic)>200 then raise exception 'Тема должна содержать не более 200 символов';end if;
 if p_slowmode_seconds is null or p_slowmode_seconds not in (0,5,10,15,30,60,120,300,600,900,1800,3600,7200,21600) then raise exception 'Недопустимый интервал медленного режима';end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is null or not public.community_channel_manager(p_community_id,auth.uid()) then raise exception 'Нет права управлять каналами';end if;
 select r.name,cc.topic,cc.slowmode_seconds into v_old_name,v_old_topic,v_old_slow from public.community_channels cc join public.rooms r on r.id=cc.room_id where cc.community_id=p_community_id and cc.room_id=p_room_id for update of cc,r;
 if not found then raise exception 'Текстовый канал не найден в этом сообществе';end if;
 if v_old_name is distinct from v_name or v_old_topic is distinct from v_topic or v_old_slow is distinct from p_slowmode_seconds then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_channels set topic=v_topic,slowmode_seconds=p_slowmode_seconds where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'text_edit',v_name || case when v_old_slow is distinct from p_slowmode_seconds then ' — медленный режим: ' || p_slowmode_seconds::text || ' сек.' else '' end);
 end if;
end $$;
revoke all on function public.list_community_channel_details(uuid),public.update_community_channel_settings(uuid,uuid,text,text,integer) from public,anon,authenticated;
grant execute on function public.list_community_channel_details(uuid),public.update_community_channel_settings(uuid,uuid,text,text,integer) to authenticated;
commit;
