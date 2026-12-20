const fs=require('fs'),assert=require('assert');let JSDOM;
try{({JSDOM}=require('jsdom'));}catch{console.log('Category DOM integration: SKIP (jsdom not installed)');process.exit(0);}
const html=fs.readFileSync('index.html','utf8'),app=fs.readFileSync('app.js','utf8').replace(/\ninit\(\);\s*$/,'');
const dom=new JSDOM(html,{url:'https://example.test',runScripts:'outside-only'}),w=dom.window;
w.matchMedia=()=>({matches:false,addEventListener(){},removeEventListener(){}});w.HTMLDialogElement.prototype.showModal=function(){this.open=true};w.HTMLDialogElement.prototype.close=function(){this.open=false};
try{
 w.eval(app+`
 user={id:'u'};client={rpc:async()=>({data:[],error:null})};
 communities=[{id:'c',name:'C',owner_id:'u',channels:['t'],voice_channels:['v'],categories:[{id:'g',name:'Секция'}],channel_categories:{t:'g',v:'g'}}];
 rooms=[{id:'t',type:'channel',displayName:'Текст',room_members:[]},{id:'v',type:'group',displayName:'Голос',room_members:[]}];selectedCommunityId='c';
 sideMembersCommunity='c';sideMembersLoadedAt=Date.now();voiceDetailsByCommunity.set('c',{limits:new Map(),expires:Date.now()+30000});
 openRoom=async id=>{window.clickedText=id};joinVoiceChannel=async id=>{window.clickedVoice=id};window.makeMember=()=>{communities[0].owner_id='other';renderRooms();};renderRooms();`);
 const q=s=>w.document.querySelector(s);assert(q('#community-category-list [data-room-id="t"]'));assert(q('#community-category-list [data-voice-id="v"]'));q('[data-room-id="t"]').click();q('[data-voice-id="v"]').click();assert.equal(w.clickedText,'t');assert.equal(w.clickedVoice,'v');
 q('[data-category-toggle]').click();assert(q('.community-category-contents').classList.contains('hidden'));q('[data-category-toggle]').click();assert(!q('.community-category-contents').classList.contains('hidden'));
 assert(q('[data-category-edit]'));w.makeMember();assert(!q('[data-category-edit]'));assert(q('[data-category-toggle]'));console.log('Categories DOM: actual markup, text/voice actions and collapse OK');
}catch(e){console.error(e);process.exitCode=1;}finally{w.close();}
