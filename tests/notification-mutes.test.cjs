const fs=require('fs'),vm=require('vm'),assert=require('assert');
const source=fs.readFileSync('app.js','utf8'),start=source.indexOf('let notificationScope=null;'),end=source.indexOf("\n$('#room-notification-open')",start);
const memory=new Map();let now=5000;class Clock extends Date{static now(){return now}}
const ctx={user:{id:'user-one'},communities:[{id:'community',channels:['channel']}],localStorage:{getItem:k=>memory.get(k)||null,setItem:(k,v)=>memory.set(k,v)},Date:Clock,JSON,Array,Number};
vm.createContext(ctx);vm.runInContext(source.slice(start,end),ctx);assert.equal(ctx.isNotificationMuted('channel'),false);
memory.set('vste-notification-mutes:user-one',JSON.stringify({'community:community':6000,'room:direct':0,'room:expired':100}));
assert.equal(ctx.isNotificationMuted('channel'),true);assert.equal(ctx.isNotificationMuted('direct'),true);assert.equal(ctx.isNotificationMuted('expired'),false);assert.equal(ctx.isNotificationMuted('other'),false);
now=7000;assert.equal(ctx.isNotificationMuted('channel'),false);assert.equal(ctx.isNotificationMuted('direct'),true);
ctx.user={id:'user-two'};assert.equal(ctx.isNotificationMuted('direct'),false);memory.set('vste-notification-mutes:user-two','bad json');assert.equal(ctx.isNotificationMuted('direct'),false);
console.log('Per-account room and community mutes, expiry and malformed storage: OK');
