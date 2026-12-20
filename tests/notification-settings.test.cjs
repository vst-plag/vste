const fs=require('fs'),vm=require('vm'),assert=require('assert');
const source=fs.readFileSync('app.js','utf8');
const start=source.indexOf('const recentNotifiedMessages=new Set();'),end=source.indexOf('\napplyAppPreferences();',start);
const shown=[];class Notification {static permission='granted';constructor(title,options){shown.push({title,options})}close(){}}
const ctx={appPreferences:{messageNotifications:true},document:{hidden:true},window:{Notification,focus(){}},Notification,user:{id:'me'},rooms:[{id:'room'}],console};vm.createContext(ctx);vm.runInContext(source.slice(start,end),ctx);
ctx.maybeNotifyMessage({id:'one',room_id:'room',sender_id:'other',content:'private'});ctx.maybeNotifyMessage({id:'one',room_id:'room',sender_id:'other'});ctx.maybeNotifyMessage({id:'two',room_id:'unknown',sender_id:'other'});ctx.maybeNotifyMessage({id:'three',room_id:'room',sender_id:'me'});assert.equal(shown.length,1);assert.equal(shown[0].options.body,'Новое сообщение');ctx.document.hidden=false;ctx.maybeNotifyMessage({id:'four',room_id:'room',sender_id:'other'});assert.equal(shown.length,1);console.log('Notifications respect visibility, room membership, privacy and duplicate events: OK');
