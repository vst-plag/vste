-- Кастомные баннеры профилей и сообществ. Изображения доступны авторизованным пользователям.
begin;
alter table public.profiles add column if not exists banner_path text;
alter table public.communities add column if not exists banner_path text;
alter table public.profiles drop constraint if exists profiles_banner_path_check;
alter table public.profiles add constraint profiles_banner_path_check check (banner_path is null or banner_path ~ ('^' || id::text || '/[0-9a-f-]+$'));
alter table public.communities drop constraint if exists communities_banner_path_check;
alter table public.communities add constraint communities_banner_path_check check (banner_path is null or banner_path ~ ('^' || owner_id::text || '/[0-9a-f-]+$'));
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('profile-banners','profile-banners',false,5242880,array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do update set public=false,file_size_limit=5242880,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists banners_read on storage.objects;
create policy banners_read on storage.objects for select to authenticated using(bucket_id='profile-banners');
drop policy if exists banners_insert on storage.objects;
create policy banners_insert on storage.objects for insert to authenticated with check (
 bucket_id='profile-banners' and split_part(name,'/',1)=auth.uid()::text
 and split_part(name,'/',2) ~ '^[0-9a-f-]+$' and split_part(name,'/',3)=''
);
-- Не удаляем файлы из Storage автоматически: старый путь может использоваться другим профилем сообщества.
create or replace function public.validate_profile_banner() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.banner_path is not null and not exists(select 1 from storage.objects where bucket_id='profile-banners' and name=new.banner_path) then raise exception 'Файл баннера не найден'; end if;
 return new;
end $$;
drop trigger if exists profile_banner_check on public.profiles;
create trigger profile_banner_check before insert or update of banner_path on public.profiles for each row execute function public.validate_profile_banner();
revoke all on function public.validate_profile_banner() from public,anon,authenticated;
create or replace function public.list_my_communities() returns jsonb language sql stable security definer set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'owner_id',c.owner_id,'description',c.description,'avatar_path',c.avatar_path,'banner_color',c.banner_color,'banner_path',c.banner_path,'traits',c.traits,
 'channels',coalesce((select jsonb_agg(cc.room_id order by cc.created_at,cc.room_id) from public.community_channels cc where cc.community_id=c.id),'[]'::jsonb),
 'voice_channels',coalesce((select jsonb_agg(vc.room_id order by vc.created_at,vc.room_id) from public.community_voice_channels vc where vc.community_id=c.id),'[]'::jsonb)) order by c.created_at),'[]'::jsonb)
 from public.communities c join public.community_members m on m.community_id=c.id where m.user_id=auth.uid();
$$;
create or replace function public.update_community_profile_with_banner(p_community_id uuid,p_name text,p_description text,p_avatar_path text,p_banner_color text,p_traits text[],p_banner_path text) returns void language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Требуется авторизация'; end if;
 if p_banner_path is not null and (p_banner_path !~ ('^' || auth.uid()::text || '/[0-9a-f-]+$') or not exists(select 1 from storage.objects where bucket_id='profile-banners' and name=p_banner_path)) then raise exception 'Файл баннера не найден'; end if;
 perform public.update_community_profile(p_community_id,p_name,p_description,p_avatar_path,p_banner_color,p_traits);
 update public.communities set banner_path=p_banner_path where id=p_community_id and owner_id=auth.uid();
 if not found then raise exception 'Изменять сообщество может только владелец'; end if;
end $$;
revoke all on function public.update_community_profile_with_banner(uuid,text,text,text,text,text[],text) from public,anon;
grant execute on function public.update_community_profile_with_banner(uuid,text,text,text,text,text[],text) to authenticated;
commit;
