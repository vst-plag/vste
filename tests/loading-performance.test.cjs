const fs = require('fs'), vm = require('vm'), assert = require('assert');
const source = fs.readFileSync('app.js','utf8');
const cacheFn = source.slice(source.indexOf('async function cachedSignedUrl('),source.indexOf('// Фрагмент ссылки'));
const roomsFn = source.slice(source.indexOf('async function loadRoomsWithLatest()'),source.indexOf('\nasync function loadRooms()'));
async function checkCaching() {
  let calls=0, complete;
  const cache=new Map(), pending=new Map();
  const ctx={mediaCacheEpoch:0,client:{storage:{from(){return {createSignedUrl(){calls++;return new Promise(resolve=>complete=resolve)}}}}},console,Date,Promise};
  vm.createContext(ctx);vm.runInContext(cacheFn,ctx);
  const p1=ctx.cachedSignedUrl('x','path',cache,pending),p2=ctx.cachedSignedUrl('x','path',cache,pending);
  await Promise.resolve();assert.equal(calls,1,'duplicate requests for a shared file');
  complete({data:{signedUrl:'signed'},error:null});assert.deepEqual(await Promise.all([p1,p2]),['signed','signed']);
  assert.equal(await ctx.cachedSignedUrl('x','path',cache,pending),'signed');assert.equal(calls,1,'cache not reused');
  const p3=ctx.cachedSignedUrl('x','other',cache,pending);await Promise.resolve();ctx.mediaCacheEpoch++;pending.clear();cache.clear();
  complete({data:{signedUrl:'old'},error:null});await p3;assert.equal(cache.size,0,'previous session leaked into cache');
}
async function checkRooms(fallback) {
  const calls=[]; const room={id:'one',room_members:[],last_message:[{content:'last'}]};
  const ctx={client:{from(table){
    const call={table};calls.push(call);
    if(table==='rooms') return {select(select){call.select=select;let q={order(field,opts){if(opts?.referencedTable){assert.equal(opts.referencedTable,'last_message');return q} if(fallback && !select.includes('last_message:')) return Promise.resolve({data:[room],error:null});return q},limit(n,opts){assert.equal(n,1);assert.equal(opts.referencedTable,'last_message');return Promise.resolve(fallback?{error:{code:'PGRST200'}}:{data:[room],error:null})}};return q}};
    assert.equal(table,'messages'); const q={select(){return q},eq(field,id){assert.equal(id,'one');return q},order(){return q},limit(){return q},async maybeSingle(){return {data:{content:'fallback'},error:null}}}; return q;
  }},Promise};
  vm.createContext(ctx);vm.runInContext(roomsFn,ctx);const result=await ctx.loadRoomsWithLatest();
  assert.equal(result.latest[0].content,fallback?'fallback':'last');assert.equal(calls.length,fallback?3:1);
  assert.ok(calls[0].select.includes('last_message:messages!messages_room_id_fkey'));
}
(async()=>{await checkCaching();await checkRooms(false);await checkRooms(true);console.log('Loading: shared signed URL cache and batched/fallback room previews: OK')})().catch(e=>{console.error(e);process.exitCode=1});
