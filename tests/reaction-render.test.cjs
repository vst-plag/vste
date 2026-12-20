// Changing a reaction must not replace the message's avatar or video elements.
const fs = require('fs'), vm = require('vm'), assert = require('assert');
const source = fs.readFileSync('app.js','utf8');
const snippet = source.slice(source.indexOf('function subscribeReactions()'),source.indexOf('\nasync function findUsers()'));
let reactions=[], writes=0, reactionNode=null;
const message={dataset:{messageId:'m'},querySelector(selector){if(selector==='.message-reactions')return reactionNode;if(selector==='.message-actions')return {};return null},insertBefore(node){reactionNode=node}};
const container={classList:{toggle(){}},scrollHeight:0,scrollTop:0,clientHeight:0,querySelectorAll:()=>[message],set innerHTML(value){writes++;this.html=value},get innerHTML(){return this.html||''}};
const rows=[{id:'m',content:'Привет',sender_id:'friend',created_at:'2025-01-01T00:00:00Z',profiles:{nickname:'Друг'}}];
const client={channel:()=>({on(){return this},subscribe(){return this}}),from(table){
  if(table==='messages'){const q={select(){return q},eq(){return q},order(){return q},async range(){return {data:rows,error:null}}};return q;}
  const q={select(){return q},async in(){return {data:reactions,error:null}}};return q;
}};
const ctx={client,user:{id:'me'},profile:{nickname:'Я'},activeRoom:{id:'room'},messageLoadVersion:0,lastMessageRender:null,lastMessageContentKey:null,currentMessages:[],messageFeaturesAvailable:false,reactionChannel:null,pendingReactions:new Map(),attachmentCache:new Map(),attachmentInFlight:new Map(),
  document:{createElement(){return {className:'',innerHTML:'',remove(){reactionNode=null}}}},$:()=>container,Map,Promise,console,escapeHTML:x=>String(x),avatarColor:()=>'',avatarContents:()=>'',resolveAvatar:async()=>{},cachedSignedUrl:async()=>'',formatTime:()=>'',renderAttachment:()=>''};
vm.createContext(ctx);vm.runInContext(snippet,ctx);
// This test targets reaction-only rendering; content reconciliation has its own DOM tests.
ctx.reconcileMessages=(target,markup)=>{target.innerHTML=markup};
(async()=>{
  await vm.runInContext("loadMessages('room')",ctx);assert.equal(writes,2,'initial text preview and complete message render');
  reactions=[{message_id:'m',user_id:'me',emoji:'👍'}];await vm.runInContext("loadMessages('room')",ctx);
  assert.equal(writes,2,'reaction update replaced messages and their avatars');assert.ok(reactionNode.innerHTML.includes('👍 1'));
  reactions=[];await vm.runInContext("loadMessages('room')",ctx);assert.equal(writes,2);assert.equal(reactionNode,null,'removed reaction remains visible');
  rows[0].content='Изменено';await vm.runInContext("loadMessages('room')",ctx);assert.equal(writes,3,'message edits should still update content');
  console.log('Reaction updates preserve message avatar/media DOM and still render content edits: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
