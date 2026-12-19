const fs = require('fs'), vm = require('vm'), assert = require('assert');
const source = fs.readFileSync('app.js', 'utf8');
const snippet = source.slice(source.indexOf('async function handleSignal(signal)'), source.indexOf('async function acceptCall()'));
const sent = [], notices = [];
const room = {id:'room', type:'direct', displayName:'Друг', room_members:[{user_id:'peer'}]};
const ctx = {
  user:{id:'me'}, rooms:[room], call:null, groupCall:null, pendingIce:new Map(),
  client:{from:()=>({insert:async row=>{sent.push(row);return {error:null}}})},
  Date, setTimeout:()=>0, notify:message=>notices.push(message),
  showCall(){}, startRinging(){}, startCallTimer(){}, stopRinging(){},
  finishCall(){ctx.call=null}, applyIce:async()=>{}, syncSidebarCall(){},
  $:()=>({textContent:''}), console
};
vm.createContext(ctx); vm.runInContext(snippet, ctx);
const signal = (id, kind='offer', payload={video:false,sdp:{}}) => ({recipient_id:'me', sender_id:'peer', room_id:'room', call_id:id, kind, payload, created_at:new Date().toISOString()});
async function receive(value){ctx.signal=value;await vm.runInContext('handleSignal(signal)',ctx)}
(async()=>{
  await receive(signal('one'));
  assert.equal(ctx.call.id,'one');
  await receive(signal('one'));
  assert.equal(sent.length,0,'duplicate offer must not be declined');
  assert.equal(ctx.call.id,'one');
  await receive(signal('two'));
  assert.equal(sent.length,1); assert.equal(sent[0].kind,'decline'); assert.equal(sent[0].payload.reason,'busy');
  assert.equal(ctx.call.id,'one','a different offer must not terminate the active call');
  await receive(signal('one','decline',{reason:'busy'}));
  assert.equal(notices.pop(),'Собеседник сейчас занят другим звонком.');
  ctx.call={id:'three',peerId:'peer',roomId:'room'};
  await receive(signal('three','decline',{}));
  assert.equal(notices.pop(),'Звонок отклонён или абонент занят.');
  console.log('Duplicate offers, busy response and legacy decline: OK');
})().catch(error=>{console.error(error);process.exitCode=1});
