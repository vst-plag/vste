const fs = require('fs'), vm = require('vm'), assert = require('assert');
const source = fs.readFileSync('app.js','utf8');
const snippet = source.slice(source.indexOf('// Пока запрос сохраняется'), source.indexOf('function clearReply()'));
const pending = new Map(), writes = [], failures = []; let resolveRpc, requests = 0, active = false, loads = 0;
const chip = {dataset:{emoji:'👍'},classList:{contains:name=>name==='active'&&active}};
const message = {dataset:{messageId:'m'},querySelectorAll:()=>[chip]};
const ctx={pendingReactions:pending,user:{id:'u'},activeRoom:{id:'room'},messageLoadVersion:0,lastMessageRender:'old',console,
  $:()=>({querySelectorAll:()=>[message]}),client:{rpc(){requests++;return new Promise(resolve=>resolveRpc=resolve)}},
  fail:e=>failures.push(e.message),loadMessages:async()=>{loads++}};
vm.createContext(ctx);vm.runInContext(snippet,ctx);
ctx.setReactionChip=(id,emoji,value,waiting)=>{active=value;writes.push({id,emoji,value,waiting})};
(async()=>{
  const first=ctx.toggleReactionInstant('room','m','👍');
  assert.equal(active,true,'reaction should appear before the server responds');
  assert.equal(ctx.messageLoadVersion,1,'older message fetches must be invalidated');
  const duplicate=ctx.toggleReactionInstant('room','m','👍');await duplicate;assert.equal(requests,1,'repeat click must not send another request');
  let merged=ctx.mergePendingReactions([],'room','u');assert.equal(merged.length,1,'pending reaction must survive stale refresh');
  assert.equal(ctx.mergePendingReactions([],'other','u').length,0,'pending reaction leaked into another room');
  resolveRpc({data:true,error:null});await first;assert.equal(pending.size,0);assert.equal(active,true);assert.equal(loads,1);assert.equal(writes.at(-1).waiting,false);
  const second=ctx.toggleReactionInstant('room','m','👍');assert.equal(active,false,'removal should be immediate');
  merged=ctx.mergePendingReactions([{message_id:'m',user_id:'u',emoji:'👍'}],'room','u');assert.equal(merged.length,0,'pending removal must survive stale refresh');
  resolveRpc({error:{message:'Ошибка сохранения'}});await second;assert.equal(active,true,'failed removal should roll back');assert.deepEqual(failures,['Ошибка сохранения']);assert.equal(pending.size,0);
  console.log('Reactions: immediate feedback, stale refresh protection, repeat-click guard and rollback: OK');
})().catch(e=>{console.error(e);process.exitCode=1});
