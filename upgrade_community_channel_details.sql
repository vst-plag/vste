-- Названия и темы текстовых каналов сообществ; существующие сообщения сохраняются.
begin;
alter table public.community_channels add column if not exists topic text not null default '';
alter table public.community_channels drop constraint if exists community_channels_topic_length;
alter table public.community_channels add constraint community_channels_topic_length check (char_length(topic)<=200);
create or replace function public.list_community_channel_details(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('room_id',room_id,'topic',topic) order by created_at,room_id) from public.community_channels where community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.update_community_channel_details(p_community_id uuid,p_room_id uuid,p_name text,p_topic text) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;v_old_name text;v_old_topic text;v_name text:=trim(p_name);v_topic text:=trim(p_topic);
begin
 if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
 if v_name is null or char_length(v_name) not between 1 and 80 then raise exception 'Название должно содержать от 1 до 80 символов'; end if;
 if v_topic is null or char_length(v_topic)>200 then raise exception 'Тема должна содержать не более 200 символов'; end if;
 select owner_id into v_owner from public.communities where id=p_community_id for update;
 if v_owner is distinct from auth.uid() then raise exception 'Изменять канал может только владелец сообщества'; end if;
 select r.name,cc.topic into v_old_name,v_old_topic from public.community_channels cc join public.rooms r on r.id=cc.room_id where cc.community_id=p_community_id and cc.room_id=p_room_id for update of cc,r;
 if not found then raise exception 'Текстовый канал не найден в этом сообществе'; end if;
 if v_old_name is distinct from v_name or v_old_topic is distinct from v_topic then
  update public.rooms set name=v_name where id=p_room_id;
  update public.community_channels set topic=v_topic where community_id=p_community_id and room_id=p_room_id;
  insert into public.community_moderation_log(community_id,actor_id,action,reason) values(p_community_id,auth.uid(),'text_edit',v_name);
 end if;
end $$;
revoke all on function public.list_community_channel_details(uuid),public.update_community_channel_details(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.list_community_channel_details(uuid),public.update_community_channel_details(uuid,uuid,text,text) to authenticated;
commit;
