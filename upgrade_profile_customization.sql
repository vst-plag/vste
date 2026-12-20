-- Выполните целиком в SQL Editor после основной схемы. Старые аккаунты и чаты сохраняются.
alter table public.profiles add column if not exists username text;
alter table public.profiles add column if not exists avatar_color text not null default '#7775f8';
alter table public.profiles add column if not exists accent_color text not null default '#7775f8';
alter table public.profiles drop constraint if exists profiles_username_format;
alter table public.profiles add constraint profiles_username_format check (username is null or username ~ '^[a-z0-9_]{3,24}$');
alter table public.profiles drop constraint if exists profiles_avatar_color_format;
alter table public.profiles add constraint profiles_avatar_color_format check (avatar_color ~ '^#[0-9a-fA-F]{6}$');
alter table public.profiles drop constraint if exists profiles_accent_color_format;
alter table public.profiles add constraint profiles_accent_color_format check (accent_color ~ '^#[0-9a-fA-F]{6}$');
create unique index if not exists profiles_username_unique on public.profiles (username) where username is not null;

-- Новые аккаунты сохраняют имя пользователя из регистрации. Старые могут выбрать его в профиле.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_nickname text; v_username text;
begin
  v_nickname := left(coalesce(nullif(trim(new.raw_user_meta_data->>'nickname'), ''), split_part(coalesce(new.email, ''), '@', 1)), 40);
  if char_length(trim(v_nickname)) < 2 then v_nickname := 'Участник'; end if;
  v_username := nullif(lower(trim(new.raw_user_meta_data->>'username')), '');
  insert into public.profiles(id, nickname, username) values (new.id, v_nickname, v_username);
  return new;
end $$;

-- Дополнительные публичные поля профиля; существующие данные не изменяются.
alter table public.profiles add column if not exists bio text not null default '';
alter table public.profiles add column if not exists banner_color text not null default '#59233c';
alter table public.profiles drop constraint if exists profiles_bio_length;
alter table public.profiles add constraint profiles_bio_length check (char_length(bio) <= 500);
alter table public.profiles drop constraint if exists profiles_banner_color_format;
alter table public.profiles add constraint profiles_banner_color_format check (banner_color ~ '^#[0-9a-fA-F]{6}$');
