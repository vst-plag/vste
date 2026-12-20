// The reaction junction creates a second PostgREST relationship between messages and profiles.
// Both the modern query and the old-schema fallback must explicitly select the author FK.
const fs = require('fs'), vm = require('vm'), assert = require('assert');
const code = fs.readFileSync('app.js','utf8');
const snippet = code.slice(code.indexOf('function subscribeReactions()'), code.indexOf('\nasync function findUsers()'));
async function run(fallback) {
  const selects = [], nodes = new Map(); let queryCount = 0;
  const el = key => { if (!nodes.has(key)) nodes.set(key,{classList:{add(){},remove(){},toggle(){}},textContent:'',innerHTML:'',scrollTop:0,scrollHeight:0,clientHeight:0}); return nodes.get(key); };
  const ctx = {client:{from(table){assert.equal(table,'messages');return {select(query){selects.push(query);return {eq(){const q={order(){return q},async range(){queryCount++;return fallback && queryCount === 1 ? {error:{code:'42703'}} : {data:[],error:null};}};return q}}}}}},
    user:{id:'me'}, profile:{nickname:'Me'}, activeRoom:{id:'room'}, messageLoadVersion:0, lastMessageRender:null, lastMessageContentKey:null, currentMessages:[], messageFeaturesAvailable:false,
    reactionChannel:null, pendingReactions:new Map(), $:el, console, Map, Promise, escapeHTML:s=>String(s), avatarColor:()=>'', avatarContents:()=>'', resolveAvatar:async()=>{}, formatTime:()=>'', renderAttachment:()=>''};
  vm.createContext(ctx);vm.runInContext(snippet,ctx); await vm.runInContext("loadMessages('room')",ctx);
  assert.equal(selects.length, fallback ? 2 : 1);
  for (const select of selects) assert.ok(select.includes('profiles!sender_id(nickname,avatar_color,avatar_path)'),select);
  assert.equal(ctx.messageFeaturesAvailable,!fallback);
}
(async()=>{await run(false);await run(true);console.log('Message author relationship: explicit sender_id in modern and fallback queries: OK')})().catch(e=>{console.error(e);process.exitCode=1});
