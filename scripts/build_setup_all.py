#!/usr/bin/env python3
"""Assemble the SQL Editor installer in a fixed dependency order (no DB needed)."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parent.parent
base = (root / 'supabase.sql').read_text(encoding='utf-8')
if '$vste_base$' in base:
    raise SystemExit('Base SQL contains the installer delimiter')
parts = [
    'upgrade_calls_files.sql',
    'upgrade_channel_members.sql',
    'upgrade_channel_roles.sql',
    'upgrade_profile_customization.sql',
    'upgrade_profile_avatars.sql',
    'upgrade_group_calls.sql',
    'upgrade_communities.sql',
    'upgrade_community_settings_deletion.sql',
    'upgrade_voice_invites.sql',
    'upgrade_discord_features.sql',
    'upgrade_friends.sql',
    'upgrade_privacy.sql',
    'upgrade_community_profile.sql',
    'upgrade_custom_banners.sql',
    'upgrade_profile_details.sql',
    'upgrade_community_leave.sql',
    'upgrade_community_moderation.sql',
    'upgrade_community_custom_roles.sql',
    'upgrade_community_audit.sql',
    'upgrade_community_role_permissions.sql',
    'upgrade_community_channel_details.sql',
    'upgrade_community_voice_settings.sql',
    'upgrade_community_invite_management.sql',
    'upgrade_community_channel_permissions.sql',
    'upgrade_community_invite_permissions.sql',
    'upgrade_community_invite_options.sql',
    'upgrade_community_slowmode.sql',
    'upgrade_community_categories.sql',
    'upgrade_community_channel_order.sql',
    'upgrade_community_pins.sql',
    'upgrade_message_history_search.sql',
    'upgrade_message_context.sql',
    'upgrade_community_message_permissions.sql',
    'upgrade_community_timeouts.sql',
    'upgrade_message_edit_conflicts.sql',
    'upgrade_message_unread.sql',
    'upgrade_message_mark_unread.sql',
    'upgrade_message_read_all.sql',
]
header = '''-- ТОЧКА: единая установка и обновление Supabase.
-- Выполняйте весь файл целиком в Supabase SQL Editor нужного проекта.
-- Новый проект: создаёт базовую схему. Существующий: сохраняет данные и применяет обновления.
-- Если базовая схема частично присутствует, выполнение остановится без изменений.
-- Всё выполняется одной транзакцией. Этот файл не развёртывает TURN Edge Function.
-- Создан автоматически: python3 scripts/build_setup_all.py
begin;

do $vste_bootstrap$
declare v_count integer;
begin
  if to_regclass('auth.users') is null or to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
    raise exception 'Нужен проект Supabase с доступными Auth и Storage';
  end if;
  if not exists(select 1 from pg_publication where pubname='supabase_realtime') then
    raise exception 'Не найдена публикация supabase_realtime';
  end if;
  select count(*) into v_count from unnest(array['profiles','rooms','room_members','messages']) n
    where to_regclass('public.' || n) is not null;
  if v_count = 0 then
    execute $vste_base$
'''
footer = '''
$vste_base$;
  elsif v_count <> 4 then
    raise exception 'Базовая схема создана частично. Остановлено без изменений: проверьте profiles, rooms, room_members и messages.';
  elsif to_regprocedure('public.is_room_member(uuid)') is null
     or to_regprocedure('public.can_send_message(uuid)') is null
     or to_regprocedure('public.create_room(text,text,uuid[])') is null then
    raise exception 'Базовые таблицы есть, но не найдены функции исходной схемы. Остановлено без изменений.';
  end if;
end
$vste_bootstrap$;
'''
chunks = [header, base, footer]
for name in parts:
    content = (root / name).read_text(encoding='utf-8')
    # The installer provides the only transaction, including the initial bootstrap.
    content = re.sub(r'^\s*(?:begin|commit);\s*$', '', content, flags=re.M | re.I)
    chunks.extend([f'\n-- ===== {name} =====\n', content.rstrip(), '\n'])
chunks.append("\n-- Обновить кэш PostgREST после изменения функций и таблиц.\nnotify pgrst, 'reload schema';\ncommit;\n")
output = ''.join(chunks)
target = root / 'setup_all.sql'
if sys.argv[1:] == ['--check']:
    if not target.exists() or target.read_text(encoding='utf-8') != output:
        raise SystemExit('setup_all.sql is out of date; run python3 scripts/build_setup_all.py')
    print('Unified SQL matches the source migrations.')
elif sys.argv[1:]:
    raise SystemExit('Usage: python3 scripts/build_setup_all.py [--check]')
else:
    target.write_text(output, encoding='utf-8')
