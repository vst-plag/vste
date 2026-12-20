-- Дополнительные поля профиля сообщества и атомарное сохранение.
begin;
alter table public.communities add column if not exists banner_color text not null default '#59233c';
alter table public.communities add column if not exists traits text[] not null default array[]::text[];
create or replace function public.valid_community_traits(p_traits text[]) returns boolean language sql immutable set search_path=public as $$
 select p_traits is not null and cardinality(p_traits)<=5 and array_position(p_traits,null) is null
   and not exists(select 1 from unnest(p_traits) t where char_length(trim(t)) not between 1 and 30);
$$;
alter table public.communities drop constraint if exists communities_banner_color_format;
alter table public.communities add constraint communities_banner_color_format check (banner_color ~ '^#[0-9a-fA-F]{6}$');
alter table public.communities drop constraint if exists communities_traits_valid;
alter table public.communities add constraint communities_traits_valid check (public.valid_community_traits(traits));
create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'traits',c.traits,
    'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
    'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
  from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.update_community_profile(p_community_id uuid,p_name text,p_description text,p_avatar_path text,p_banner_color text,p_traits text[]) returns void language plpgsql security definer set search_path=public as $$
declare v_traits text[];
begin
  if p_banner_color is null or p_banner_color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Неверный цвет баннера'; end if;
  if not public.valid_community_traits(p_traits) then raise exception 'Допускается до пяти особенностей длиной до 30 символов'; end if;
  select coalesce(array_agg(trim(t) order by ord),array[]::text[]) into v_traits from unnest(p_traits) with ordinality as a(t,ord);
  perform public.update_community_settings(p_community_id,p_name,p_description,p_avatar_path);
  update public.communities set banner_color=p_banner_color,traits=v_traits where id=p_community_id and owner_id=auth.uid();
  if not found then raise exception 'Изменять сообщество может только владелец'; end if;
end $$;
revoke all on function public.update_community_profile(uuid,text,text,text,text,text[]) from public,anon;
grant execute on function public.update_community_profile(uuid,text,text,text,text,text[]) to authenticated;
commit;
