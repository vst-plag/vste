-- Настройки голосовых каналов. Существующий лимит по умолчанию остаётся равным 4.
begin;
alter table public.community_voice_channels add column if not exists user_limit integer not null default 4;
alter table public.community_voice_channels drop constraint if exists community_voice_channels_user_limit_check;
alter table public.community_voice_channels add constraint community_voice_channels_user_limit_check check (user_limit between 1 and 4);
create or replace function public.list_community_voice_details(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',room_id,'user_limit',user_limit) order by created_at,room_id) from public.community_voice_channels where community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.update_community_voice_settings(p_community_id uuid,p_room_id uuid,p_name text,p_user_limit integer) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_name text:=trim(p_name);v_old_name text;v_old_limit integer;v_active integer;
begin
 if auth.uid() is null then raise exception 'Требуется авторизация';end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов';end if;
 if p_user_limit is null or p_user_limit not between 1 and 4 then raise exception 'Лимит должен быть от 1 до 4 участников';end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is distinct from auth.uid() then raise exception 'Изменять канал может только владелец сообщества';end if;
 select r.name,vc.user_limit into v_old_name,v_old_limit from public.community_voice_channels vc join public.rooms r on r.id=vc.room_id where vc.community_id=p_community_id and vc.room_id=p_room_id for update of vc,r;
 if not found then raise exception 'Голосовой канал не найден в этом сообществе';end if;
 select count(*) into v_active from public.voice_sessions where room_id=p_room_id and expires_at>now();
 if p_user_limit<v_active then raise exception 'Сейчас в канале % участников. Сначала дождитесь, пока кто-то выйдет',v_active;end if;
 if v_old_name is distinct from v_name or v_old_limit is distinct from p_user_limit then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_voice_channels set user_limit=p_user_limit where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'voice_edit',v_name || ' — лимит ' || p_user_limit::text);
 end if;
end $$;
-- Та же блокировка строки используется для входа и изменения лимита.
create or replace function public.join_voice_channel(p_room_id uuid,p_session_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare v_limit integer;
begin
 if auth.uid() is null or p_session_id is null then raise exception 'Требуется авторизация';end if;
 select user_limit into v_limit from public.community_voice_channels where room_id=p_room_id for update;
 if not found or not exists(select 1 from public.room_members where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Нет доступа к голосовому каналу';end if;
 delete from public.voice_sessions where room_id=p_room_id and expires_at<=now();
 if exists(select 1 from public.voice_sessions where room_id=p_room_id and user_id=auth.uid()) then raise exception 'Вы уже вошли в этот канал на другом устройстве';end if;
 if (select count(*) from public.voice_sessions where room_id=p_room_id)>=v_limit then raise exception 'Голосовой канал заполнен (лимит: %)',v_limit;end if;
 insert into public.voice_sessions values(p_room_id,auth.uid(),p_session_id,now()+interval '90 seconds');
 return public.voice_channel_roster(p_room_id);
end $$;
revoke all on function public.list_community_voice_details(uuid),public.update_community_voice_settings(uuid,uuid,text,integer),public.join_voice_channel(uuid,uuid) from public,anon,authenticated;
grant execute on function public.list_community_voice_details(uuid),public.update_community_voice_settings(uuid,uuid,text,integer),public.join_voice_channel(uuid,uuid) to authenticated;
commit;
