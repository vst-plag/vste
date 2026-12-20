-- Выполните после upgrade_voice_invites.sql. Существующие сообщения и сообщества сохраняются.
begin;
alter table public.messages add column if not exists reply_to uuid references public.messages(id) on delete set null;
alter table public.messages add column if not exists edited_at timestamptz;
create table if not exists public.message_reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null check (emoji in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎')),
  primary key(message_id,user_id,emoji)
);
alter table public.message_reactions drop constraint if exists message_reactions_emoji_check;
alter table public.message_reactions add constraint message_reactions_emoji_check check (emoji in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎'));
alter table public.message_reactions enable row level security;
drop policy if exists reactions_read on public.message_reactions;
create policy reactions_read on public.message_reactions for select to authenticated using (
  exists(select 1 from public.messages m where m.id=message_id and public.is_room_member(m.room_id))
);
create or replace function public.validate_message_reply() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if TG_OP='INSERT' then new.edited_at := null; end if;
  if new.reply_to is not null and not exists(select 1 from public.messages where id=new.reply_to and room_id=new.room_id) then raise exception 'Сообщение для ответа не найдено в этом чате'; end if;
  return new;
end $$;
drop trigger if exists message_reply_check on public.messages;
create trigger message_reply_check before insert or update of reply_to,room_id on public.messages for each row execute function public.validate_message_reply();
create or replace function public.edit_message(p_message_id uuid,p_content text) returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null or p_content is null or char_length(trim(p_content)) not between 1 and 4000 then raise exception 'Введите сообщение длиной до 4000 символов'; end if;
  update public.messages set content=trim(p_content),edited_at=now() where id=p_message_id and sender_id=auth.uid() and public.can_send_message(room_id);
  if not found then raise exception 'Редактировать можно только свои сообщения в доступном чате'; end if;
end $$;
-- Каждый участник может удалить только собственное сообщение для всех в доступной комнате.
create or replace function public.delete_own_message(p_message_id uuid) returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
  delete from public.messages where id=p_message_id and sender_id=auth.uid() and public.is_room_member(room_id);
  if not found then raise exception 'Сообщение не найдено или нет доступа'; end if;
end $$;
revoke all on function public.delete_own_message(uuid) from public,anon;
grant execute on function public.delete_own_message(uuid) to authenticated;
create or replace function public.toggle_message_reaction(p_message_id uuid,p_emoji text) returns boolean language plpgsql security definer set search_path=public as $$
declare v_added boolean;
begin
  if auth.uid() is null or p_emoji not in ('👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎') or p_emoji is null then raise exception 'Недопустимая реакция'; end if;
  if not exists(select 1 from public.messages where id=p_message_id and public.is_room_member(room_id)) then raise exception 'Сообщение недоступно'; end if;
  if exists(select 1 from public.messages m join public.rooms r on r.id=m.room_id where m.id=p_message_id and r.type='direct' and not public.direct_contact_allowed(r.id)) then raise exception 'Действие недоступно'; end if;
  -- Блокировка исключает гонку двух переключений одного пользователя.
  perform 1 from public.messages where id=p_message_id for update;
  delete from public.message_reactions where message_id=p_message_id and user_id=auth.uid() and emoji=p_emoji;
  if found then return false; end if;
  insert into public.message_reactions(message_id,user_id,emoji) values(p_message_id,auth.uid(),p_emoji);
  return true;
end $$;
revoke all on function public.edit_message(uuid,text), public.toggle_message_reaction(uuid,text), public.validate_message_reply() from public,anon;
grant execute on function public.edit_message(uuid,text), public.toggle_message_reaction(uuid,text) to authenticated;
grant select on public.message_reactions to authenticated;
do $$ begin
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='message_reactions') then
    alter publication supabase_realtime add table public.message_reactions;
  end if;
end $$;

-- Простая роль администратора: владелец назначает администраторов, они могут удалять обычных участников.
alter table public.community_members add column if not exists role text not null default 'member';
alter table public.community_members drop constraint if exists community_members_role_check;
alter table public.community_members add constraint community_members_role_check check (role in ('member','admin'));
create or replace function public.list_community_members(p_community_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  if auth.uid() is null or not exists(select 1 from public.community_members where community_id=p_community_id and user_id=auth.uid()) then raise exception 'Нет доступа к сообществу'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',m.user_id,'role',m.role,'name',p.nickname,'username',p.username,'avatar_path',p.avatar_path,'avatar_color',p.avatar_color) order by p.nickname) from public.community_members m join public.profiles p on p.id=m.user_id where m.community_id=p_community_id),'[]'::jsonb);
end $$;
create or replace function public.set_community_admin(p_community_id uuid,p_user_id uuid,p_admin boolean) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null or v_owner<>auth.uid() then raise exception 'Назначать администраторов может только владелец'; end if;
  if p_user_id is null or p_user_id=v_owner or p_admin is null then raise exception 'Неверный участник или роль'; end if;
  update public.community_members set role=case when p_admin then 'admin' else 'member' end where community_id=p_community_id and user_id=p_user_id;
  if not found then raise exception 'Участник не найден'; end if;
end $$;
create or replace function public.remove_community_member(p_community_id uuid,p_user_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare v_owner uuid; v_actor text; v_target text;
begin
  select owner_id into v_owner from public.communities where id=p_community_id for update;
  if v_owner is null or auth.uid() is null then raise exception 'Сообщество недоступно'; end if;
  select role into v_actor from public.community_members where community_id=p_community_id and user_id=auth.uid();
  select role into v_target from public.community_members where community_id=p_community_id and user_id=p_user_id;
  if v_actor is null or (v_owner<>auth.uid() and v_actor<>'admin') then raise exception 'Недостаточно прав'; end if;
  if v_target is null or p_user_id=v_owner or p_user_id=auth.uid() or (v_owner<>auth.uid() and v_target='admin') then raise exception 'Нельзя удалить этого участника'; end if;
  delete from public.voice_sessions where user_id=p_user_id and room_id in (select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.room_members where user_id=p_user_id and room_id in (select room_id from public.community_channels where community_id=p_community_id union select room_id from public.community_voice_channels where community_id=p_community_id);
  delete from public.community_members where community_id=p_community_id and user_id=p_user_id;
end $$;
revoke all on function public.list_community_members(uuid), public.set_community_admin(uuid,uuid,boolean), public.remove_community_member(uuid,uuid) from public,anon;
grant execute on function public.list_community_members(uuid), public.set_community_admin(uuid,uuid,boolean), public.remove_community_member(uuid,uuid) to authenticated;
commit;
