-- Выполните после upgrade_profile_customization.sql. Существующие профили сохраняются.
alter table public.profiles add column if not exists avatar_path text;
alter table public.profiles drop constraint if exists profiles_avatar_path_check;
alter table public.profiles add constraint profiles_avatar_path_check check (
  avatar_path is null or avatar_path ~ ('^' || id::text || '/[0-9a-f-]+$')
);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-avatars', 'profile-avatars', false, 3145728, array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do update set public = false, file_size_limit = 3145728,
  allowed_mime_types = array['image/jpeg','image/png','image/webp','image/gif'];

drop policy if exists profile_avatars_read on storage.objects;
create policy profile_avatars_read on storage.objects for select to authenticated
using (bucket_id = 'profile-avatars');
drop policy if exists profile_avatars_insert on storage.objects;
create policy profile_avatars_insert on storage.objects for insert to authenticated with check (
  bucket_id = 'profile-avatars' and split_part(name, '/', 1) = auth.uid()::text
  and split_part(name, '/', 2) ~ '^[0-9a-f-]+$' and split_part(name, '/', 3) = ''
);
drop policy if exists profile_avatars_delete on storage.objects;
create policy profile_avatars_delete on storage.objects for delete to authenticated using (
  bucket_id = 'profile-avatars' and split_part(name, '/', 1) = auth.uid()::text
);
