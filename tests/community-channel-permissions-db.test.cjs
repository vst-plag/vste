// Optional integration test: install @electric-sql/pglite externally and set NODE_PATH.
const fs=require('fs'),assert=require('assert');let PGlite;
try{({PGlite}=require('@electric-sql/pglite'));}catch{console.log('Channel permission database integration: SKIP (@electric-sql/pglite not installed)');process.exit(0);}
(async()=>{
 const d=new PGlite();await d.exec(`create role anon;create role authenticated;create schema auth;create schema storage;create table auth.users(id uuid primary key,email text,raw_user_meta_data jsonb);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);create table storage.objects(id uuid default gen_random_uuid(),bucket_id text,name text);alter table storage.objects enable row level security;create publication supabase_realtime;grant usage on schema public,auth to authenticated;`);
 const sql=fs.readFileSync('setup_all.sql','utf8').replace('create extension if not exists pgcrypto;','');await d.exec(sql);
 const ids=[1,2,3,4].map(x=>`00000000-0000-4000-8000-${String(x).padStart(12,'0')}`);
 for(let i=0;i<ids.length;i++)await d.query('insert into auth.users(id,email,raw_user_meta_data) values($1,$2,$3)',[ids[i],`u${i}@example.test`,JSON.stringify({nickname:`User ${i}`,username:`user${i}`})]);
 const as=async i=>d.query("select set_config('request.jwt.claim.sub',$1,false)",[ids[i]]);
 const denied=async(fn,label)=>{let error;try{await fn()}catch(e){error=e}assert(error,`must reject ${label}`)};
 await as(0);const c=(await d.query("select create_community('Home') id")).rows[0].id,other=(await d.query("select create_community('Other') id")).rows[0].id;
 await d.query('select add_community_members($1,$2::uuid[])',[c,ids.slice(1,3)]);
 const role=(await d.query("select create_community_custom_role($1,'Channels','#aa0055') id",[c])).rows[0].id;
 await d.query('select set_community_custom_role($1,$2,$3,true)',[c,role,ids[1]]);
 let text=(await d.query("select create_community_channel($1,'text') id",[c])).rows[0].id,voice=(await d.query("select create_community_voice($1,'voice') id",[c])).rows[0].id;
 const attempts=[()=>d.query("select create_community_channel($1,'x')",[c]),()=>d.query("select create_community_voice($1,'x')",[c]),()=>d.query("select update_community_channel_details($1,$2,'x','')",[c,text]),()=>d.query("select update_community_voice_settings($1,$2,'x',2)",[c,voice]),()=>d.query('select delete_community_channel($1)',[text]),()=>d.query('select delete_community_voice($1)',[voice])];
 await d.exec('set role authenticated');
 for(const u of [1,2,3]){await as(u);for(let i=0;i<attempts.length;i++)await denied(attempts[i],`actor ${u}, operation ${i}`)}
 await as(1);await denied(()=>d.query('select set_custom_role_channel_management($1,$2,true)',[c,role]),'self-grant');
 let list=(await d.query('select list_my_communities() x')).rows[0].x;assert.strictEqual(list.find(x=>x.id===c).can_manage_channels,false);
 await as(0);await denied(()=>d.query('select set_custom_role_channel_management($1,$2,true)',[other,role]),'foreign role');
 await d.query('select set_custom_role_channel_management($1,$2,true)',[c,role]);await as(1);
 list=(await d.query('select list_my_communities() x')).rows[0].x;assert.strictEqual(list.find(x=>x.id===c).can_manage_channels,true);
 await d.query("select update_community_channel_details($1,$2,'renamed','topic')",[c,text]);await d.query("select update_community_voice_settings($1,$2,'talk',2)",[c,voice]);
 await denied(()=>d.query("select create_community_channel($1,'hack')",[other]),'other community');
 await denied(()=>d.query('select create_community_invite($1)',[c]),'invites');await denied(()=>d.query('select delete_community($1)',[c]),'community deletion');
 await denied(()=>d.query("select moderate_community_ban($1,$2,true,'')",[c,ids[2]]),'moderation');
 await denied(()=>d.query('select set_community_custom_role($1,$2,$3,true)',[c,role,ids[2]]),'role management');
 await denied(()=>d.query("select update_community_voice_settings($1,$2,'invalid',5)",[c,voice]),'voice limit');
 await d.query('select delete_community_channel($1)',[text]);await d.query('select delete_community_voice($1)',[voice]);
 text=(await d.query("select create_community_channel($1,'new') id",[c])).rows[0].id;voice=(await d.query("select create_community_voice($1,'new voice') id",[c])).rows[0].id;
 await d.exec('reset role');assert.strictEqual((await d.query('select created_by from rooms where id=$1',[text])).rows[0].created_by,ids[0]);await d.exec('set role authenticated');
 await as(0);await d.query('select set_custom_role_channel_management($1,$2,false)',[c,role]);await as(1);
 for(let i=0;i<attempts.length;i++)await denied(attempts[i],`revoked operation ${i}`);
 await as(0);await d.query('select set_custom_role_channel_management($1,$2,true)',[c,role]);await d.query('select set_community_custom_role($1,$2,$3,false)',[c,role,ids[1]]);await as(1);await denied(attempts[0],'unassigned');
 await d.exec('reset role');const logs=(await d.query("select reason from community_moderation_log where community_id=$1 and action='role_permissions'",[c])).rows;assert.strictEqual(logs.length,3);assert(logs.every(x=>x.reason.includes('управление каналами')));
 await d.exec(sql);assert.strictEqual((await d.query('select can_manage_channels from community_custom_roles where id=$1',[role])).rows[0].can_manage_channels,true);
 await as(0);await d.query('select delete_community($1)',[c]);await d.close();console.log('Channel management database: authorization, scope, revoke, audit and reinstall OK');
})().catch(e=>{console.error(e);process.exitCode=1});
