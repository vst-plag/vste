-- Необязательные публичные поля карточки профиля.
begin;
alter table public.profiles add column if not exists status_text text not null default '';
alter table public.profiles add column if not exists pronouns text not null default '';
alter table public.profiles drop constraint if exists profiles_status_text_length;
alter table public.profiles add constraint profiles_status_text_length check (char_length(status_text)<=80);
alter table public.profiles drop constraint if exists profiles_pronouns_length;
alter table public.profiles add constraint profiles_pronouns_length check (char_length(pronouns)<=40);
commit;
