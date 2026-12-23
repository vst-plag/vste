// Вставьте URL проекта и публичный anon (или publishable) ключ из Supabase.
const SUPABASE_URL = 'https://klvnmrslzxjikoistbio.supabase.co';
const SUPABASE_ANON_KEY = 'sb_publishable_BGvxljROPAMOQhYg6UJc5Q_bKKjc1g8';

const $ = (selector) => document.querySelector(selector);
const escapeHTML = (value = '') => String(value).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const initial = (name) => (name || '?').trim().charAt(0).toUpperCase();
const validColor = (value) => /^#[0-9a-f]{6}$/i.test(value || '') ? value : '#7775f8';
// Прежний стандартный фиолетовый отображаем как новый базовый малиновый.
const themeColor = (value) => !value || value.toLowerCase() === '#7775f8' ? '#ad0754' : validColor(value);
// Не меняем сохранённые пользователем цвета, но старый цвет по умолчанию заменяем бордовым.
const avatarColor = (value) => !value || value.toLowerCase() === '#7775f8' ? '#59233c' : validColor(value);
const usernameLabel = (value) => value ? '@' + value : 'Имя пользователя не задано';
const avatarCache = new Map(), avatarInFlight = new Map();
const bannerCache = new Map(), bannerInFlight = new Map();
const attachmentCache = new Map(), attachmentInFlight = new Map();
let mediaCacheEpoch = 0;
async function cachedSignedUrl(bucket, path, cache, inFlight) {
  const cached = cache.get(path); if (cached && cached.until > Date.now()) return cached.url;
  if (inFlight.has(path)) return inFlight.get(path);
  const epoch = mediaCacheEpoch, storage = client.storage.from(bucket);
  const request = Promise.resolve().then(async () => {
    const {data,error} = await storage.createSignedUrl(path,3600);
    if (error || !data?.signedUrl) return null;
    if (epoch === mediaCacheEpoch) {cache.set(path,{url:data.signedUrl,until:Date.now()+50*60*1000});if(cache.size>500)cache.delete(cache.keys().next().value);}
    return data.signedUrl;
  }).catch(error => { console.warn('Не удалось загрузить файл:',error); return null; }).finally(() => {
    if (inFlight.get(path) === request) inFlight.delete(path);
  });
  inFlight.set(path,request); return request;
}
// Группируем подпись уникальных путей, не сохраняя ссылки между сессиями.
async function prefetchSignedUrls(bucket,paths,cache,inFlight){
 const unique=[...new Set(paths.filter(Boolean))].filter(path=>!(cache.get(path)?.until>Date.now()) && !inFlight.has(path));
 const storage=client.storage.from(bucket),epoch=mediaCacheEpoch;
 for(let i=0;i<unique.length;i+=50){
  const chunk=unique.slice(i,i+50);
  const batch=Promise.resolve().then(async()=>{
   try{if(typeof storage.createSignedUrls==='function'){const {data,error}=await storage.createSignedUrls(chunk,3600);if(!error && Array.isArray(data) && data.length===chunk.length)return data;}}catch(error){console.warn('Пакетная подпись недоступна:',error);}
   return Promise.all(chunk.map(async path=>{try{const {data,error}=await storage.createSignedUrl(path,3600);return error?null:data;}catch(_){return null;}}));
  }).catch(()=>chunk.map(()=>null));
  chunk.forEach((path,index)=>{
   const request=batch.then(rows=>{const item=rows[index],url=item && !item.error && (item.signedUrl || item.signedURL);if(url && epoch===mediaCacheEpoch){cache.set(path,{url,until:Date.now()+50*60*1000});if(cache.size>500)cache.delete(cache.keys().next().value);}return url || null;}).finally(()=>{if(inFlight.get(path)===request)inFlight.delete(path);});
   inFlight.set(path,request);
  });
 }
}
// Фрагмент ссылки не отправляется серверу сайта; сохраняем его до входа в аккаунт.
let pendingCommunityInvite = null;
try {
  const fragment = new URLSearchParams(location.hash.slice(1)), token = fragment.get('invite');
  if (token && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(token)) {
    pendingCommunityInvite = token; sessionStorage.setItem('pendingCommunityInvite', token);
    fragment.delete('invite'); history.replaceState(null, '', location.pathname + location.search + (fragment.toString() ? '#' + fragment : ''));
  } else pendingCommunityInvite = sessionStorage.getItem('pendingCommunityInvite');
} catch (_) {}
async function resolveAvatar(person) {
  if (!person?.avatar_path) return;
  const url = await cachedSignedUrl('profile-avatars',person.avatar_path,avatarCache,avatarInFlight);
  if (url) person.avatar_url = url;
}

async function resolveBanner(person) {
  if (!person?.banner_path) return;
  const url = await cachedSignedUrl('profile-banners',person.banner_path,bannerCache,bannerInFlight);
  if (url) person.banner_url = url;
}
function paintBanner(element, color, url) {
  const background=validColor(color || '#59233c');
  const image=url ? `url(${JSON.stringify(url)})` : 'none';
  if (element.style.backgroundColor!==background) element.style.backgroundColor=background;
  if (element.style.backgroundImage!==image) element.style.backgroundImage=image;
}
function validBannerFile(file) {return !!file && ['image/jpeg','image/png','image/webp','image/gif'].includes(file.type) && file.size<=5*1024*1024;}

function avatarContents(person, name) {
  return person?.avatar_url ? `<img src="${escapeHTML(person.avatar_url)}" alt="" loading="lazy" decoding="async">` : escapeHTML(initial(name));
}

const formatTime = (date) => {
  const d = new Date(date), now = new Date();
  return d.toDateString() === now.toDateString() ? d.toLocaleTimeString('ru-RU', {hour:'2-digit', minute:'2-digit', hour12: typeof appPreferences !== 'undefined' && appPreferences.timeFormat === '12'}) : d.toLocaleDateString('ru-RU', {day:'2-digit', month:'2-digit'});
};
let blockedUsers = [], blocksAvailable = false, blocksVersion = 0, selectedCardId = null, directPermission = {roomId:null,allowed:true};
let communities = [], selectedCommunityId = null, communityAvailable = false, communityDialogMode = 'community';
const channelDetailsByCommunity=new Map(), channelDetailsInFlight=new Map();
let channelSettingsContext=null;
const voiceDetailsByCommunity=new Map(), voiceDetailsInFlight=new Map();
let voiceSettingsContext=null;
let friends = [], friendsAvailable = false, friendsViewOpen = false, friendsTab = 'friends', friendsVersion = 0, friendsChannel = null, friendsRefreshTimer = null;
const pendingReactions = new Map();
let messagePageRoom=null, messagePageLimit=100;
let currentMessages = [], replyMessage = null, messageLoadVersion = 0, lastMessageRender = null, lastMessageContentKey = null, messageFeaturesAvailable = false, reactionChannel = null, voiceRosterCache = new Map(), voiceRosterLoading = false;
let client, user, profile, rooms = [], activeRoom = null, filter = 'all', authMode = 'login', selectedUsers = [], realtime, refreshTimer, searchTimer, toastTimer, loadVersion = 0, roomRefreshInterval;
function notify(text) { const el = $('#toast'); el.textContent = text; el.classList.add('show'); clearTimeout(toastTimer); toastTimer = setTimeout(() => el.classList.remove('show'), 4000); }
function fail(error) { console.error(error); notify(error?.message || 'Что-то пошло не так. Попробуйте ещё раз.'); }
function setBusy(button, busy) { button.disabled = busy; }
function updatePresence() { const online = navigator.onLine; $('.profile small').innerHTML = `<i class="online-dot" style="background:${online ? '#64ce9d' : '#888'}"></i> ${online ? 'В сети' : 'Не в сети'}`; $('.account-online').style.background = online ? '#49bc83' : '#80848e'; }
window.addEventListener('online', updatePresence); window.addEventListener('offline', updatePresence);
function showAuth() { $('#app').classList.add('hidden'); $('#auth').classList.remove('hidden'); }
function showApp() { $('#auth').classList.add('hidden'); $('#app').classList.remove('hidden'); }

async function init() {
  if (!window.supabase || SUPABASE_URL.includes('YOUR_PROJECT') || SUPABASE_ANON_KEY.includes('YOUR_SUPABASE')) {
    showAuth(); notify('Укажите SUPABASE_URL и SUPABASE_ANON_KEY в app.js'); return;
  }
  try {
    client = window.supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);
    const {data, error} = await client.auth.getSession(); if (error) throw error;
    if (data.session) await startSession(data.session.user); else showAuth();
    client.auth.onAuthStateChange((event, session) => {
      if (event === 'SIGNED_OUT') resetSession();
      else if (event === 'USER_UPDATED' && session && user?.id === session.user.id) user = session.user;
      else if (event === 'SIGNED_IN' && session && (!user || user.id !== session.user.id)) setTimeout(() => startSession(session.user).catch(fail), 0);
    });
  } catch (error) { showAuth(); fail(error); }
}
async function startSession(currentUser) {
  if (user && user.id !== currentUser.id) { composerDrafts.clear(); $('#message-input').value=''; resizeComposer(); resetUnreadState(); }
  user = currentUser;loadCollapsedCommunityCategories(currentUser.id);syncDraftSetting();
  const {data, error} = await client.from('profiles').select('*').eq('id', user.id).single();
  if (error) throw error;
  if (user?.id !== currentUser.id) return;
  profile = data; applyProfile();
  const sessionProfile = profile;
  resolveAvatar(sessionProfile).then(() => { if (profile === sessionProfile && user?.id === currentUser.id) applyProfile(); }).catch(console.error);
  showApp(); updatePresence(); subscribe(); subscribeCalls();
  const initialRooms=loadRooms().catch(error=>{fail(error);});
  loadBlocks().catch(console.error);
  if (pendingCommunityInvite) {loadFriends().catch(console.error);await initialRooms;if(user?.id===currentUser.id)await acceptCommunityInvite();}
  else if (user?.id===currentUser.id && !activeRoom) openFriendsView('friends');
  if(user?.id!==currentUser.id)return;
  clearInterval(roomRefreshInterval); roomRefreshInterval = setInterval(() => { if (user && (!document.hidden || call)) { loadRooms().catch(console.error); loadFriends().catch(console.error); loadBlocks().catch(console.error); refreshContactPermissions().catch(console.error); if (activeRoom) loadMessages(activeRoom.id).catch(console.error); } }, 15000);
}
function resetSession() {
  finishCall(false); finishGroupCall(false); if (callChannel && client) client.removeChannel(callChannel); callChannel = null;
  if (realtime && client) client.removeChannel(realtime);
  if (reactionChannel && client) client.removeChannel(reactionChannel); reactionChannel = null;
  if (friendsChannel && client) client.removeChannel(friendsChannel); friendsChannel = null; clearTimeout(friendsRefreshTimer);
  blockedUsers = []; blocksAvailable = false; selectedCardId = null; ++blocksVersion; contactPermissionVersions.clear(); directPermission = {roomId:null,allowed:true};
  friends = []; friendsAvailable = false; friendsViewOpen = false; friendsTab = 'friends'; ++friendsVersion; $('#friends-view').classList.add('hidden');
  clearInterval(roomRefreshInterval);
  if ($('#profile-dialog').open) $('#profile-dialog').close();
  if ($('#community-settings-dialog').open) $('#community-settings-dialog').close();
  if ($('#user-card-dialog').open) $('#user-card-dialog').close();
  $('#account-email').value = ''; $('#account-id').value = ''; $('#password-change-form').reset(); $('#email-change-form').reset();
  document.documentElement.style.removeProperty('--accent');
  if ($('#members-dialog').open) $('#members-dialog').close();
  if ($('#invite-dialog').open) $('#invite-dialog').close();
  if ($('#community-timeout-dialog').open) $('#community-timeout-dialog').close();
  if ($('#community-members-dialog').open) $('#community-members-dialog').close();
  if ($('#notification-scope-dialog').open) $('#notification-scope-dialog').close();
  if ($('#community-channel-settings-dialog').open) $('#community-channel-settings-dialog').close();
  if ($('#community-voice-settings-dialog').open) $('#community-voice-settings-dialog').close();
  if ($('#community-invite-link-dialog').open) $('#community-invite-link-dialog').close();
  if ($('#community-invite-options-dialog').open) $('#community-invite-options-dialog').close();
  if ($('#community-pins-dialog').open) $('#community-pins-dialog').close();
  if ($('#history-search-dialog').open) $('#history-search-dialog').close();
  if ($('#message-context-dialog').open) $('#message-context-dialog').close();
  if ($('#message-edit-dialog').open) $('#message-edit-dialog').close();
  $('#message-context-list').replaceChildren();
  $('#history-search-query').value='';$('#history-search-results').replaceChildren();
  $('#community-pins-list').replaceChildren();
  $('#community-invite-link').value='';
  composerDrafts.clear(); $('#message-input').value=''; resizeComposer(); resetUnreadState();
  mediaCacheEpoch++; collapsedCommunityCategories.clear(); channelDetailsByCommunity.clear();channelDetailsInFlight.clear();voiceDetailsByCommunity.clear();voiceDetailsInFlight.clear(); avatarCache.clear(); avatarInFlight.clear(); bannerCache.clear(); bannerInFlight.clear(); attachmentCache.clear(); attachmentInFlight.clear(); lastMessageRender = null; lastMessageContentKey = null; pendingReactions.clear(); clearAvatarPreview(); clearReply(); currentMessages = []; messageFeaturesAvailable = false; ++messageLoadVersion; voiceRosterCache.clear(); communities = []; selectedCommunityId = null; communityAvailable = false;
  realtime = null; user = null; profile = null; rooms = []; activeRoom = null; ++loadVersion; syncCommunitySide(null);
  $('#app').classList.remove('chat-open'); $('#chat').classList.add('hidden'); $('#empty-state').classList.remove('hidden'); showAuth();
}
function subscribe() {
  if (realtime) client.removeChannel(realtime);
  realtime = client.channel('messenger-updates-' + user.id)
    .on('postgres_changes', {event:'INSERT', schema:'public', table:'messages'}, payload => {
      maybeNotifyMessage(payload.new); scheduleRefresh();
      if (activeRoom && payload.new.room_id === activeRoom.id) loadMessages(activeRoom.id).catch(fail);
    })
    .on('postgres_changes', {event:'UPDATE', schema:'public', table:'messages'}, payload => { if (activeRoom && payload.new.room_id === activeRoom.id) loadMessages(activeRoom.id).catch(fail); scheduleRefresh(); })
    .on('postgres_changes', {event:'DELETE', schema:'public', table:'messages'}, payload => { if (activeRoom && (!payload.old?.id || currentMessages.some(m => m.id === payload.old.id))) loadMessages(activeRoom.id).catch(fail); scheduleRefresh(); })
    .on('postgres_changes', {event:'*', schema:'public', table:'room_members'}, () => scheduleRefresh())
    .subscribe(status => {
      if (status === 'SUBSCRIBED') { scheduleRefresh(); if (activeRoom) loadMessages(activeRoom.id).catch(fail); }
      $('#connection-label').textContent = status === 'SUBSCRIBED' ? 'Подключено' : status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' ? 'Нет подключения' : 'Подключение...';
      $('.connection-dot').style.background = status === 'SUBSCRIBED' ? '#64ce9d' : '#e3aa73';
    });
}
function scheduleRefresh() { clearTimeout(refreshTimer); refreshTimer = setTimeout(() => loadRooms().catch(fail), 250); }
async function loadRoomsWithLatest() {
  const columns = 'id,name,type,created_by,created_at,room_members(user_id,role,profiles(id,nickname,username,avatar_color,avatar_path))';
  const result = await client.from('rooms').select(columns + ',last_message:messages!messages_room_id_fkey(content,created_at,sender_id)')
    .order('created_at',{ascending:false}).order('created_at',{ascending:false,referencedTable:'last_message'}).limit(1,{referencedTable:'last_message'});
  if (!result.error) {
    return {data:result.data,latest:result.data.map(r => Array.isArray(r.last_message) ? (r.last_message[0] || null) : (r.last_message || null))};
  }
  // Например, если имя внешнего ключа изменено в существующем проекте.
  const fallback = await client.from('rooms').select(columns).order('created_at',{ascending:false});
  if (fallback.error) throw fallback.error;
  const latest = await Promise.all(fallback.data.map(async room => {
    const message = await client.from('messages').select('content,created_at,sender_id').eq('room_id',room.id).order('created_at',{ascending:false}).limit(1).maybeSingle();
    if (message.error) throw message.error; return message.data;
  }));
  return {data:fallback.data,latest};
}
async function loadRooms() {
  if (!user) return;
  const uid = user.id, version = ++loadVersion;
  // Одним запросом получаем комнаты и последнее сообщение каждой из них.
  // Для старой/изменённой схемы сохраняем прежний способ с отдельными запросами.
  const [roomResult, communityResult] = await Promise.all([
    loadRoomsWithLatest(), client.rpc('list_my_communities')
  ]);
  if (communityResult.error && !['PGRST202','42883'].includes(communityResult.error.code)) throw communityResult.error;
  const loadedCommunities = communityResult.error ? [] : (communityResult.data || []);
  const data = roomResult.data, latest = roomResult.latest;
  const people=[...loadedCommunities,...data.flatMap(r => r.room_members.map(m => m.profiles))];
  await Promise.all([prefetchSignedUrls('profile-avatars',people.map(p=>p?.avatar_path),avatarCache,avatarInFlight),prefetchSignedUrls('profile-banners',loadedCommunities.map(c=>c.banner_path),bannerCache,bannerInFlight)]);
  for(const person of people){const entry=avatarCache.get(person?.avatar_path);if(entry?.until>Date.now())person.avatar_url=entry.url;}
  for(const community of loadedCommunities){const entry=bannerCache.get(community.banner_path);if(entry?.until>Date.now())community.banner_url=entry.url;}
  const imagesReady=Promise.all([...people.map(resolveAvatar),...loadedCommunities.map(resolveBanner)]);
  if (!user || user.id !== uid || version !== loadVersion) return;
  communities = loadedCommunities; communityAvailable = !communityResult.error;
  if (selectedCommunityId && !communities.some(c => c.id === selectedCommunityId)) selectedCommunityId = null;
  rooms = data.map((r, i) => ({...r, last:latest[i], displayName:r.type === 'direct' ? (r.room_members.find(m => m.user_id !== uid)?.profiles?.nickname || 'Личный чат') : r.name}));
  if (groupCall?.voice && !rooms.some(r => r.id === groupCall.roomId)) { notify('Голосовой канал больше недоступен.'); finishGroupCall(false); }
  rooms.sort((a,b) => new Date(b.last?.created_at || b.created_at) - new Date(a.last?.created_at || a.created_at));
  if (activeRoom) {
    const refreshed = rooms.find(r => r.id === activeRoom.id);
    if (refreshed) { activeRoom = refreshed; updateChatHeader(); if ($('#members-dialog').open) renderMembers(); }
    else {
      if (call?.roomId === activeRoom.id) finishCall(false); if (groupCall?.roomId === activeRoom.id) finishGroupCall(false);
      activeRoom = null; $('#messages').innerHTML = ''; $('#chat').classList.add('hidden'); $('#empty-state').classList.remove('hidden'); $('#app').classList.remove('chat-open');
      if ($('#members-dialog').open) $('#members-dialog').close(); if ($('#invite-dialog').open) $('#invite-dialog').close();
      syncCallDock(); notify('Доступ к чату больше недоступен.');
    }
  }
  renderRooms(); refreshUnreadCounts().catch(console.error); if (selectedCommunityId) refreshVisibleVoiceRoster().catch(console.error);
  imagesReady.then(()=>{if(user?.id===uid && version===loadVersion){renderRooms();if(activeRoom)updateChatHeader();}}).catch(console.error);
}
// Личные отметки прочтения: старые проекты без RPC продолжают открывать чаты.
let unreadCounts=new Map(),unreadMarked=new Map(),unreadInFlight=new Map(),unreadVersion=0,unreadGeneration=0,unreadDisplayedRoom=null,unreadPause=null,manualUnreadInFlight=new Map(),readScopeInFlight=null;
function resetUnreadState(){unreadCounts.clear();unreadMarked.clear();unreadInFlight.clear();manualUnreadInFlight.clear();if(readScopeInFlight?.button?._readScopeToken===readScopeInFlight){setBusy(readScopeInFlight.button,false);delete readScopeInFlight.button._readScopeToken;}readScopeInFlight=null;unreadPause=null;++unreadVersion;++unreadGeneration;unreadDisplayedRoom=null;$('#jump-latest-messages').classList.add('hidden');updateManualUnreadNotice();}
function unreadFor(id){return unreadCounts.get(id) || 0;}
function unreadLabel(count){return count>=100?'99+':String(count);}
async function refreshUnreadCounts(){
 const uid=user?.id,epoch=mediaCacheEpoch,version=++unreadVersion,generation=unreadGeneration;if(!uid)return;
 const {data,error}=await client.rpc('list_my_unread_counts');if(user?.id!==uid || mediaCacheEpoch!==epoch || version!==unreadVersion || generation!==unreadGeneration)return;
 if(error){if(!['PGRST202','42883'].includes(error.code))console.warn('Не удалось обновить непрочитанные сообщения:',error);return;}
 const validRooms=new Set(rooms.map(r=>r.id)),next=new Map();for(const row of Array.isArray(data)?data:[]){const n=Number(row.count);if(validRooms.has(row.room_id) && Number.isInteger(n) && n>0)next.set(row.room_id,Math.min(n,100));}
 if(next.size!==unreadCounts.size || [...next].some(([id,count])=>unreadCounts.get(id)!==count)){unreadCounts=next;renderRooms();updateJumpLatest();updateScopeReadButton();}
}
function readableAtBottom(roomId){const box=$('#messages');return !!user && activeRoom?.id===roomId && unreadDisplayedRoom===roomId && !document.hidden && !$('#chat').classList.contains('hidden') && !(window.matchMedia('(max-width:700px)').matches && !$('#app').classList.contains('chat-open')) && box.scrollHeight-box.scrollTop-box.clientHeight<120;}
function queueReadMark(roomId){
 if(!readableAtBottom(roomId) || unreadInFlight.has(roomId) || manualUnreadInFlight.has(roomId) || readScopeIncludes(readScopeInFlight,roomId) || unreadPause?.roomId===roomId)return;
 const message=currentMessages[currentMessages.length-1],uid=user.id,epoch=mediaCacheEpoch,generation=unreadGeneration;if(!message?.id || unreadMarked.get(roomId)===message.id)return;
 const token={messageId:message.id};unreadInFlight.set(roomId,token);
 token.done=Promise.resolve().then(()=>client.rpc('mark_room_read',{p_room_id:roomId,p_message_id:token.messageId})).then(({error})=>{
  if(user?.id!==uid || mediaCacheEpoch!==epoch || unreadGeneration!==generation || unreadInFlight.get(roomId)!==token)return;
  if(error){if(!['PGRST202','42883'].includes(error.code))console.warn('Не удалось отметить чат прочитанным:',error);return;}
  unreadMarked.set(roomId,token.messageId);refreshUnreadCounts().catch(console.error);token.succeeded=true;
 }).catch(console.error).finally(()=>{if(unreadInFlight.get(roomId)!==token)return;unreadInFlight.delete(roomId);if(token.succeeded && user?.id===uid && mediaCacheEpoch===epoch && unreadGeneration===generation && currentMessages[currentMessages.length-1]?.id!==token.messageId)queueReadMark(roomId);});
}
function updateManualUnreadNotice(){
 const notice=$('#manual-unread-notice'),resume=$('#manual-unread-resume'),state=unreadPause;
 const visible=!!state && activeRoom?.id===state.roomId;notice.classList.toggle('hidden',!visible);
 const text=state?.pending?'Отмечаем сообщения непрочитанными…':'Сообщения отмечены непрочитанными. Автоматическое прочтение приостановлено.';
 $('#manual-unread-text').textContent=window.VsteI18n?.t(text) || text;
 resume.disabled=!!state?.pending;updateScopeReadButton();
}
async function markMessageUnread(roomId,messageId,button){
 const uid=user?.id,epoch=mediaCacheEpoch,generation=unreadGeneration;
 if(!uid || activeRoom?.id!==roomId || manualUnreadInFlight.has(roomId) || button.disabled)return;
 if(readScopeIncludes(readScopeInFlight,roomId))return notify('Дождитесь завершения отметки прочитанного.');
 const previous=unreadPause?.roomId===roomId && !unreadPause.pending ? unreadPause : null,state={roomId,messageId,pending:true};manualUnreadInFlight.set(roomId,state);unreadPause=state;button.disabled=true;updateManualUnreadNotice();
 try{
  const existing=unreadInFlight.get(roomId);if(existing?.done)await existing.done;
  if(user?.id!==uid || mediaCacheEpoch!==epoch || unreadGeneration!==generation || activeRoom?.id!==roomId || unreadPause!==state || !currentMessages.some(m=>m.id===messageId))return;
  const {error}=await client.rpc('mark_room_unread',{p_room_id:roomId,p_message_id:messageId});
  if(user?.id!==uid || mediaCacheEpoch!==epoch || unreadGeneration!==generation)return;
  if(error)throw error;
  unreadMarked.delete(roomId);refreshUnreadCounts().catch(console.error);state.pending=false;
  if(unreadPause===state && activeRoom?.id===roomId)updateManualUnreadNotice();
 }catch(error){
  if(user?.id===uid && mediaCacheEpoch===epoch && unreadGeneration===generation && unreadPause===state){unreadPause=previous;updateManualUnreadNotice();if(['PGRST202','42883'].includes(error.code))notify('Для отметок непрочитанного выполните актуальный setup_all.sql.');else fail(error);}
 }finally{
  if(manualUnreadInFlight.get(roomId)===state)manualUnreadInFlight.delete(roomId);button.disabled=false;
  if(unreadPause===state && state.pending){unreadPause=previous;updateManualUnreadNotice();if(user?.id===uid && mediaCacheEpoch===epoch && unreadGeneration===generation && activeRoom?.id===roomId)notify('Сообщение больше недоступно.');}
  if(user?.id===uid && mediaCacheEpoch===epoch && unreadGeneration===generation && unreadPause!==state && activeRoom?.id===roomId)queueReadMark(roomId);
 }
}
document.addEventListener('vste-language-changed',()=>{updateManualUnreadNotice();if(activeRoom){lastMessageRender=null;loadMessages(activeRoom.id).catch(console.error);}});
$('#manual-unread-resume').addEventListener('click',()=>{const state=unreadPause;if(!state || state.pending || activeRoom?.id!==state.roomId)return;unreadPause=null;updateManualUnreadNotice();queueReadMark(state.roomId);});
function readScopeIncludes(scope,roomId){return !!scope && !!roomId && (scope.rooms.has(roomId) || (scope.type==='community' && !!communities.find(c=>c.id===scope.id)?.channels?.includes(roomId)));}
function updateScopeReadButton(){const roomId=activeRoom?.id;$('#mark-room-read').classList.toggle('hidden',!roomId || (!unreadFor(roomId) && unreadPause?.roomId!==roomId));}
async function markReadScope(type,id,button){
 const uid=user?.id,epoch=mediaCacheEpoch,generation=unreadGeneration;if(!uid || !id || button.disabled || !['room','community'].includes(type))return;
 const community=type==='community' ? communities.find(c=>c.id===id) : null;
 if((type==='room' && activeRoom?.id!==id) || (type==='community' && (!community || selectedCommunityId!==id)))return;
 if(readScopeInFlight)return notify('Дождитесь завершения отметки прочитанного.');
 const state={type,id,uid,epoch,generation,button,rooms:new Set(type==='room'?[id]:(community.channels || []))};
 if([...manualUnreadInFlight.keys()].some(room=>readScopeIncludes(state,room)))return notify('Дождитесь завершения отметки непрочитанного.');
 const prompt=type==='room'?'Пометить весь чат прочитанным, включая ещё не загруженные сообщения?':'Пометить прочитанными все текстовые каналы сообщества, включая ещё не загруженные сообщения?';
 if(!window.confirm(window.VsteI18n?.t(prompt) || prompt))return;
 if(user?.id!==uid || mediaCacheEpoch!==epoch || unreadGeneration!==generation || (type==='room' && activeRoom?.id!==id) || (type==='community' && (selectedCommunityId!==id || !communities.some(c=>c.id===id))))return;
 if(readScopeInFlight || [...manualUnreadInFlight.keys()].some(room=>readScopeIncludes(state,room)))return notify('Дождитесь завершения другой отметки.');
 readScopeInFlight=state;button._readScopeToken=state;setBusy(button,true);
 try{
  const waits=[...unreadInFlight.entries()].filter(([room])=>readScopeIncludes(state,room)).map(([,token])=>token.done).filter(Boolean);await Promise.all(waits);
  if(user?.id!==uid || mediaCacheEpoch!==epoch || unreadGeneration!==generation || readScopeInFlight!==state || (type==='room' && activeRoom?.id!==id) || (type==='community' && (selectedCommunityId!==id || !communities.some(c=>c.id===id))))return;
  const {error}=await client.rpc(type==='room'?'mark_room_latest_read':'mark_community_read',type==='room'?{p_room_id:id}:{p_community_id:id});
  if(user?.id!==uid || mediaCacheEpoch!==epoch || unreadGeneration!==generation || readScopeInFlight!==state)return;if(error)throw error;
  for(const room of unreadMarked.keys())if(readScopeIncludes(state,room))unreadMarked.delete(room);
  if(unreadPause && readScopeIncludes(state,unreadPause.roomId)){unreadPause=null;updateManualUnreadNotice();}
  refreshUnreadCounts().catch(console.error);notify(window.VsteI18n?.t('Отмечено прочитанным.') || 'Отмечено прочитанным.');
 }catch(error){if(user?.id===uid && mediaCacheEpoch===epoch && unreadGeneration===generation && readScopeInFlight===state){if(['PGRST202','42883'].includes(error.code))notify('Для отметок прочитанного выполните актуальный setup_all.sql.');else fail(error);}}
 finally{if(readScopeInFlight===state)readScopeInFlight=null;if(button._readScopeToken===state){setBusy(button,false);delete button._readScopeToken;}if(user?.id===uid && mediaCacheEpoch===epoch && unreadGeneration===generation && activeRoom && readScopeIncludes(state,activeRoom.id))queueReadMark(activeRoom.id);}
}
$('#mark-room-read').addEventListener('click',()=>{if(activeRoom)markReadScope('room',activeRoom.id,$('#mark-room-read'));});
function updateJumpLatest(){
 const button=$('#jump-latest-messages'),box=$('#messages'),roomId=activeRoom?.id;
 const show=!!roomId && unreadDisplayedRoom===roomId && box.scrollHeight-box.scrollTop-box.clientHeight>=120;
 button.classList.toggle('hidden',!show);const count=roomId ? unreadFor(roomId) : 0;
 button.textContent=count ? `Непрочитанные: ${unreadLabel(count)} ↓` : 'К последним сообщениям ↓';
 button.setAttribute('aria-label',count ? `Перейти к последним сообщениям, непрочитанных: ${count>=100?'более 99':count}` : 'Перейти к последним сообщениям');
}
function onUnreadMessagesRendered(roomId){unreadDisplayedRoom=roomId;updateJumpLatest();queueReadMark(roomId);}
$('#messages').addEventListener('scroll',()=>{updateJumpLatest();if(activeRoom)queueReadMark(activeRoom.id);},{passive:true});
$('#jump-latest-messages').addEventListener('click',()=>{const roomId=activeRoom?.id;if(!roomId || unreadDisplayedRoom!==roomId)return;const box=$('#messages');box.scrollTop=box.scrollHeight;updateJumpLatest();queueReadMark(roomId);});
document.addEventListener('visibilitychange',()=>{if(!document.hidden && user && activeRoom)loadMessages(activeRoom.id).catch(console.error);});
function renderRailChannels() {
  const servers = $('#rail-communities'); servers.classList.toggle('hidden', !communities.length);
  // Не пересоздаём иконки при смене выбранного сообщества или обновлении чатов.
  const old = new Map([...servers.children].map(node => [node.dataset.communityId,node]));
  const wanted = new Set(); let position = servers.firstElementChild;
  for(const community of communities){
    const id=String(community.id); wanted.add(id); let button=old.get(id);
    if(!button){button=document.createElement('button');button.type='button';button.className='rail-nav-button rail-channel';button.dataset.communityId=id;}
    const name=community.name || '',active=selectedCommunityId===community.id;
    button.classList.toggle('active',active);button.setAttribute('aria-pressed',String(active));
    button.title=name;button.setAttribute('aria-label',`Сообщество: ${name}`);
    const image=button.querySelector('.community-icon');
    if(community.avatar_url){
      if(!image){const img=document.createElement('img');img.className='community-icon';img.alt='';img.loading='lazy';img.decoding='async';img.src=community.avatar_url;button.replaceChildren(img);}
      else if(image.getAttribute('src')!==community.avatar_url)image.src=community.avatar_url;
    }else if(!button.firstElementChild || button.firstElementChild.tagName!=='SPAN' || button.firstElementChild.textContent!==initial(name)){
      const label=document.createElement('span');label.textContent=initial(name);button.replaceChildren(label);
    }
    const count=(community.channels || []).reduce((sum,room)=>sum+unreadFor(room),0);let badge=button.querySelector('.unread-badge');
    if(count){if(!badge){badge=document.createElement('span');badge.className='unread-badge rail-unread';button.appendChild(badge);}badge.textContent=unreadLabel(count);badge.setAttribute('aria-label',`Непрочитанных сообщений: ${count>=100?'более 99':count}`);}else badge?.remove();
    if(button!==position)servers.insertBefore(button,position);
    position=button.nextElementSibling;
  }
  for(const node of [...servers.children])if(!wanted.has(node.dataset.communityId))node.remove();
}

// Список показывается только для выбранного сообщества; без вымышленных онлайн-статусов.
let sideMembersCommunity=null,sideMembersLoadedAt=0,sideMembersVersion=0,sideMembersLoading=false;
function syncCommunitySide(community){
 const panel=$('#community-side-members'),toggle=$('#community-side-toggle'),conversation=$('#conversation');
 const id=community?.id || null;
 if(id!==sideMembersCommunity){sideMembersCommunity=id;sideMembersLoadedAt=0;sideMembersLoading=false;++sideMembersVersion;panel.classList.remove('mobile-open');toggle.setAttribute('aria-expanded','false');$('#community-side-list').textContent=id?'Загрузка участников...':'';}
 panel.classList.toggle('hidden',!id);conversation.classList.toggle('has-community-members',!!id);toggle.classList.toggle('hidden',!id);
 if(id && !sideMembersLoading && Date.now()-sideMembersLoadedAt>=15000)loadCommunitySide(id).catch(console.error);
}
async function loadCommunitySide(id){
 const version=++sideMembersVersion, uid=user?.id;sideMembersLoading=true;
 try{
  const [membersResult,rolesResult]=await Promise.all([client.rpc('list_community_members',{p_community_id:id}),client.rpc('list_community_custom_roles',{p_community_id:id})]);
  if(membersResult.error)throw membersResult.error;
  const members=membersResult.data || []; await Promise.all(members.map(resolveAvatar));
  if(version!==sideMembersVersion || selectedCommunityId!==id || user?.id!==uid)return;
  const community=communities.find(c=>c.id===id);if(!community)return;
  const roles=rolesResult.error?[]:(rolesResult.data?.roles || []), assignments=rolesResult.error?[]:(rolesResult.data?.assignments || []),byRole=new Map(roles.map(r=>[r.id,r]));
  const groups=[['ВЛАДЕЛЕЦ',members.filter(m=>m.id===community.owner_id)],['АДМИНИСТРАТОРЫ',members.filter(m=>m.id!==community.owner_id && m.role==='admin')],['МОДЕРАТОРЫ',members.filter(m=>m.id!==community.owner_id && m.role!=='admin' && m.can_moderate)],['УЧАСТНИКИ',members.filter(m=>m.id!==community.owner_id && m.role!=='admin' && !m.can_moderate)]];
  const markup=groups.filter(([,items])=>items.length).map(([name,items])=>`<div class="community-side-group">${name} — ${items.length}</div>`+items.map(m=>{const labels=assignments.filter(a=>a.user_id===m.id).map(a=>byRole.get(a.role_id)?.name).filter(Boolean).join(' · ');return `<button type="button" class="community-side-person" data-profile-id="${escapeHTML(m.id)}" aria-label="Профиль: ${escapeHTML(m.name || 'Участник')}"><span class="avatar" style="background:${avatarColor(m.avatar_color)}">${avatarContents(m,m.name)}</span><span class="community-side-copy"><strong>${escapeHTML(m.name || 'Участник')}</strong>${labels?`<small>${escapeHTML(labels)}</small>`:''}</span></button>`;}).join('')).join('') || '<div class="list-empty">Нет участников.</div>';
  if($('#community-side-list').innerHTML!==markup)$('#community-side-list').innerHTML=markup;sideMembersLoadedAt=Date.now();
 }catch(error){if(version===sideMembersVersion && user?.id===uid){$('#community-side-list').textContent='Не удалось загрузить участников.';sideMembersLoadedAt=Date.now();}console.error(error);}
 finally{if(version===sideMembersVersion)sideMembersLoading=false;}
}
$('#community-side-toggle').addEventListener('click',()=>{const panel=$('#community-side-members'),open=panel.classList.toggle('mobile-open');$('#community-side-toggle').setAttribute('aria-expanded',String(open));});
$('#community-side-close').addEventListener('click',()=>{$('#community-side-members').classList.remove('mobile-open');$('#community-side-toggle').setAttribute('aria-expanded','false');$('#community-side-toggle').focus();});
const collapsedCommunityCategories=new Set();
function collapsedCategoryStorageKey(uid){return uid ? `vste-collapsed-categories:${uid}` : null;}
function loadCollapsedCommunityCategories(uid){
 collapsedCommunityCategories.clear();if(!uid)return;
 try{const items=JSON.parse(localStorage.getItem(collapsedCategoryStorageKey(uid)) || '[]');if(!Array.isArray(items))return;for(const key of items.slice(0,500)){if(typeof key!=='string' || key.length>200 || !key.startsWith(`${uid}:`))continue;const parts=key.split(':');if(parts.length===3 && parts[1] && parts[2])collapsedCommunityCategories.add(key);}}catch(_){}
}
function saveCollapsedCommunityCategories(uid){
 if(!uid)return;while(collapsedCommunityCategories.size>500)collapsedCommunityCategories.delete(collapsedCommunityCategories.values().next().value);
 try{localStorage.setItem(collapsedCategoryStorageKey(uid),JSON.stringify([...collapsedCommunityCategories].filter(key=>key.startsWith(`${uid}:`))));}catch(_){}
}
window.addEventListener('storage',event=>{const uid=user?.id;if(!uid || (event.key!==null && event.key!==collapsedCategoryStorageKey(uid)))return;loadCollapsedCommunityCategories(uid);if(selectedCommunityId)renderRooms();});
let openCommunityMenuId=null;
function closeCommunityMenu(){openCommunityMenuId=null;$('#community-menu').classList.add('hidden');$('#community-menu-toggle').setAttribute('aria-expanded','false');}
function canManageCommunityChannels(community,uid=user?.id){return !!community && !!uid && user?.id===uid && (community.owner_id===uid || community.can_manage_channels===true);}
function canManageCommunityInvites(community,uid=user?.id){return !!community && !!uid && user?.id===uid && (community.owner_id===uid || community.can_manage_invites===true);}
function renderRooms() {
  const query = $('#search').value.trim().toLocaleLowerCase();
  const voiceIds = new Set(communities.flatMap(c => c.voice_channels || []));
  const list = rooms.filter(r => r.type !== 'channel' && !voiceIds.has(r.id) && (filter === 'all' || r.type === filter) && (r.displayName.toLocaleLowerCase().includes(query) || (r.type === 'direct' && r.room_members.some(m => m.user_id !== user.id && m.profiles?.username?.includes(query.replace(/^@/, ''))))));
  $('#room-count').textContent = rooms.filter(r => r.type !== 'channel').length; $('#list-count').textContent = list.length;
  renderRailChannels();
  document.querySelectorAll('[data-rail-filter]').forEach(b => { const active = !selectedCommunityId && b.dataset.railFilter === filter; b.classList.toggle('active', active); b.setAttribute('aria-pressed', String(active)); });
  const community = communities.find(c => c.id === selectedCommunityId);
  syncCommunitySide(community);
  if (openCommunityMenuId && openCommunityMenuId !== community?.id) closeCommunityMenu();
  $('#friends-open').classList.toggle('active',friendsViewOpen && !community);
  $('#community-panel').classList.toggle('hidden', !community);
  for (const selector of ['.sidebar-search', '.sidebar-header', '#friends-open', '#filters', '.list-heading', '#room-list']) $(selector).classList.toggle('hidden', !!community);
  if (community) {
    if(activeRoom && community.channels.includes(activeRoom.id) && !$('#community-channel-settings-dialog').open) refreshCommunityChannelDetails(community.id);
    if((community.voice_channels || []).length && !$('#community-voice-settings-dialog').open) refreshCommunityVoiceDetails(community.id);
    $('#community-name').textContent = community.name;
    const isOwner=community.owner_id===user.id,canManageChannels=canManageCommunityChannels(community),canManageInvites=canManageCommunityInvites(community); document.querySelector('[data-community-menu-action="settings"]').classList.toggle('hidden',!isOwner);for(const action of ['invite','revoke-invites']) document.querySelector(`[data-community-menu-action="${action}"]`).classList.toggle('hidden',!canManageInvites);for(const action of ['channel','voice','category']) document.querySelector(`[data-community-menu-action="${action}"]`).classList.toggle('hidden',!canManageChannels);document.querySelector('[data-community-menu-action="leave"]').classList.toggle('hidden',isOwner);
    $('#community-description').textContent = community.description || ''; $('#community-description').classList.toggle('hidden', !community.description);
    paintBanner($('#community-banner'),community.banner_color,community.banner_url); $('#community-banner').classList.remove('hidden');
    const traits=Array.isArray(community.traits)?community.traits:[]; $('#community-traits').innerHTML=traits.map(t=>`<span>${escapeHTML(t)}</span>`).join(''); $('#community-traits').classList.toggle('hidden',!traits.length);
    $('#community-settings-open').classList.toggle('hidden', community.owner_id !== user.id);
    $('#community-create-channel').classList.toggle('hidden', !canManageChannels);
    $('#community-create-voice').classList.toggle('hidden', !canManageChannels);
    $('#community-copy-invite').classList.toggle('hidden', !canManageInvites);
    const grouped=community.channel_categories || {},categories=Array.isArray(community.categories)?community.categories:[],known=new Set(categories.map(c=>c.id));
    const categoryFor=id=>known.has(grouped[id])?grouped[id]:null;
    const textRow=r=>{const n=typeof unreadFor==='function'?unreadFor(r.id):0;return `<button type="button" class="community-channel ${activeRoom?.id === r.id ? 'active' : ''}" data-room-id="${escapeHTML(r.id)}"><span>#</span> ${escapeHTML(r.displayName)}${n?`<span class="unread-badge" aria-label="Непрочитанных сообщений: ${n>=100?'более 99':n}">${n>=100?'99+':n}</span>`:''}</button>`;};
    const voiceRow=r=>`<div class="voice-channel-block"><div class="community-voice-row"><button type="button" class="community-channel ${groupCall?.voice && groupCall.roomId === r.id ? 'active' : ''}" data-voice-id="${escapeHTML(r.id)}"><span>◖</span> ${escapeHTML(r.displayName)}</button>${voiceCapacityLabel(community.id,r.id)}${canManageChannels ? `<button type="button" class="voice-settings-open" data-voice-settings="${escapeHTML(r.id)}" aria-label="Настройки голосового канала ${escapeHTML(r.displayName)}" title="Настроить канал">⚙</button><button type="button" class="voice-delete" data-delete-voice="${escapeHTML(r.id)}" aria-label="Удалить голосовой канал ${escapeHTML(r.displayName)}" title="Удалить канал">×</button>` : ''}</div><div class="voice-participants">${(voiceRosterCache.get(r.id) || []).map(p => `<div class="voice-participant"><span class="voice-participant-avatar">${escapeHTML(initial(p.name))}</span>${escapeHTML(p.name || 'Участник')}</div>`).join('')}</div></div>`;
    const textRooms=community.channels.map(id=>rooms.find(r=>r.id===id)).filter(Boolean),voiceRooms=(community.voice_channels||[]).map(id=>rooms.find(r=>r.id===id)).filter(Boolean);
    $('#community-channel-list').innerHTML=textRooms.filter(r=>!categoryFor(r.id)).map(textRow).join('');
    $('#community-voice-list').innerHTML=voiceRooms.filter(r=>!categoryFor(r.id)).map(voiceRow).join('');
    $('#community-category-list').innerHTML=categories.map((category,index)=>{const closed=collapsedCommunityCategories.has(`${user.id}:${community.id}:${category.id}`),id=escapeHTML(category.id),name=escapeHTML(category.name),categoryUnread=typeof unreadFor==='function'?textRooms.filter(r=>categoryFor(r.id)===category.id).reduce((sum,r)=>sum+unreadFor(r.id),0):0;return `<section class="community-category"><div class="community-category-heading"><button type="button" class="community-category-toggle" data-category-toggle="${id}" aria-expanded="${!closed}">${closed?'▸':'▾'} ${name}${categoryUnread?` <span class="unread-badge" aria-label="Непрочитанных сообщений: ${categoryUnread>=100?'более 99':categoryUnread}">${categoryUnread>=100?'99+':categoryUnread}</span>`:''}</button>${canManageChannels?`<button type="button" class="voice-settings-open" data-category-up="${id}" aria-label="Переместить категорию ${name} выше" title="Выше" ${index===0?'disabled':''}>↑</button><button type="button" class="voice-settings-open" data-category-down="${id}" aria-label="Переместить категорию ${name} ниже" title="Ниже" ${index===categories.length-1?'disabled':''}>↓</button><button type="button" class="voice-settings-open" data-category-edit="${id}" aria-label="Изменить категорию ${name}" title="Изменить категорию">⚙</button><button type="button" class="voice-delete" data-category-delete="${id}" aria-label="Удалить категорию ${name}" title="Удалить категорию">×</button>`:''}</div><div class="community-category-contents ${closed?'hidden':''}">${textRooms.filter(r=>categoryFor(r.id)===category.id).map(textRow).join('')}${voiceRooms.filter(r=>categoryFor(r.id)===category.id).map(voiceRow).join('')}</div></section>`;}).join('');
  }
  const markup = list.length ? list.map(r => `<button class="room-row ${activeRoom?.id === r.id ? 'active' : ''}" data-id="${r.id}"><span class="avatar ${r.type}" ${r.type === 'direct' ? `style="background:${avatarColor(r.room_members.find(m => m.user_id !== user.id)?.profiles?.avatar_color)}"` : ''}>${r.type === 'channel' ? '♬' : r.type === 'direct' ? avatarContents(r.room_members.find(m => m.user_id !== user.id)?.profiles, r.displayName) : escapeHTML(initial(r.displayName))}</span><span class="room-copy"><span class="room-top"><strong>${escapeHTML(r.displayName)}</strong><span class="room-top-end"><time>${r.last ? formatTime(r.last.created_at) : ''}</time>${unreadFor(r.id)?`<span class="unread-badge" aria-label="Непрочитанных сообщений: ${unreadFor(r.id)>=100?'более 99':unreadFor(r.id)}">${unreadLabel(unreadFor(r.id))}</span>`:''}</span></span><span class="room-preview">${escapeHTML(r.last?.content || 'Пока нет сообщений')}</span></span></button>`).join('') : '<div class="list-empty">Здесь пока ничего нет.<br>Начните новый разговор ✨</div>';
  // Обновляем строки по id, не уничтожая изображения при каждом выборе чата или обновлении сообщений.
  const container = $('#room-list'), template = document.createElement('template');
  template.innerHTML = markup;
  const existing = new Map([...container.querySelectorAll(':scope > .room-row')].map(row => [row.dataset.id, row]));
  const wanted = new Set(); let position = container.firstElementChild;
  for (const fresh of [...template.content.children]) {
    let node = fresh;
    if (fresh.classList.contains('room-row')) {
      wanted.add(fresh.dataset.id);
      const previous = existing.get(fresh.dataset.id);
      if (previous) {
        previous.className = fresh.className;
        const oldAvatar = previous.querySelector('.avatar'), newAvatar = fresh.querySelector('.avatar');
        if (oldAvatar.outerHTML !== newAvatar.outerHTML) oldAvatar.replaceWith(newAvatar);
        const oldCopy = previous.querySelector('.room-copy'), newCopy = fresh.querySelector('.room-copy');
        if (oldCopy.innerHTML !== newCopy.innerHTML) oldCopy.innerHTML = newCopy.innerHTML;
        node = previous;
      }
    }
    if (node !== position) container.insertBefore(node, position);
    position = node.nextElementSibling;
  }
  for (const row of [...container.children]) {
    if (!row.classList.contains('room-row') || !wanted.has(row.dataset.id)) {
      if (list.length || row !== container.firstElementChild) row.remove();
    }
  }
}
// Темы каналов загружаются отдельно, чтобы старая база не блокировала чаты.
async function loadCommunityChannelDetails(communityId,force=false){
 if(!user)throw new Error('Требуется авторизация.');
 const cached=channelDetailsByCommunity.get(communityId);
 if(!force && cached && cached.expires>Date.now()){if(cached.error)throw cached.error;return cached.topics;}
 if(channelDetailsInFlight.has(communityId))return channelDetailsInFlight.get(communityId);
 const uid=user.id,epoch=mediaCacheEpoch;
 const request=Promise.resolve().then(async()=>{
  const {data,error}=await client.rpc('list_community_channel_details',{p_community_id:communityId});
  if(error)throw error;
  const topics=new Map((data || []).map(item=>[item.room_id,item.topic || ''])),slowmodes=new Map((data || []).map(item=>[item.room_id,Number(item.slowmode_seconds)||0]));
  if(user?.id===uid && epoch===mediaCacheEpoch){channelDetailsByCommunity.set(communityId,{topics,slowmodes,expires:Date.now()+30000});if(activeRoom && communities.find(c=>c.id===communityId)?.channels.includes(activeRoom.id))updateChatHeader();}
  return topics;
 }).catch(error=>{if(user?.id===uid && epoch===mediaCacheEpoch)channelDetailsByCommunity.set(communityId,{topics:cached?.topics || new Map(),slowmodes:cached?.slowmodes || new Map(),error,expires:Date.now()+30000});throw error;}).finally(()=>{if(channelDetailsInFlight.get(communityId)===request)channelDetailsInFlight.delete(communityId);});
 channelDetailsInFlight.set(communityId,request);return request;
}
function refreshCommunityChannelDetails(communityId){const cached=channelDetailsByCommunity.get(communityId);if(cached && cached.expires>Date.now())return;loadCommunityChannelDetails(communityId).catch(error=>console.warn('Не удалось загрузить темы каналов:',error));}
// Настройки голосовых каналов кешируются отдельно и не задерживают отображение чатов.
async function loadCommunityVoiceDetails(communityId,force=false){
 if(!user)throw new Error('Требуется авторизация.');const cached=voiceDetailsByCommunity.get(communityId);
 if(!force && cached && cached.expires>Date.now()){if(cached.error)throw cached.error;return cached.limits;}
 if(voiceDetailsInFlight.has(communityId))return voiceDetailsInFlight.get(communityId);
 const uid=user.id,epoch=mediaCacheEpoch;
 const request=Promise.resolve().then(async()=>{const {data,error}=await client.rpc('list_community_voice_details',{p_community_id:communityId});if(error)throw error;
  const limits=new Map((data || []).filter(x=>Number.isInteger(x.user_limit) && x.user_limit>=1 && x.user_limit<=4).map(x=>[x.room_id,x.user_limit]));
  if(user?.id===uid && epoch===mediaCacheEpoch){voiceDetailsByCommunity.set(communityId,{limits,expires:Date.now()+30000});if(selectedCommunityId===communityId)renderRooms();}return limits;
 }).catch(error=>{if(user?.id===uid && epoch===mediaCacheEpoch)voiceDetailsByCommunity.set(communityId,{limits:cached?.limits || new Map(),error,expires:Date.now()+30000});throw error;}).finally(()=>{if(voiceDetailsInFlight.get(communityId)===request)voiceDetailsInFlight.delete(communityId);});
 voiceDetailsInFlight.set(communityId,request);return request;
}
function refreshCommunityVoiceDetails(communityId){const cached=voiceDetailsByCommunity.get(communityId);if(cached && cached.expires>Date.now())return;loadCommunityVoiceDetails(communityId).catch(error=>console.warn('Не удалось загрузить параметры голосовых каналов:',error));}
function voiceCapacityLabel(communityId,roomId){const limit=voiceDetailsByCommunity.get(communityId)?.limits.get(roomId),roster=voiceRosterCache.get(roomId);return limit && roster ? `<small class="voice-capacity" title="Участников / лимит">${roster.length}/${limit}</small>` : '';}
function updateChatHeader() {
  if (!activeRoom) return;
  $('#chat-title').textContent = activeRoom.displayName;
  const count = activeRoom.room_members.length;
  const kind = {direct:'Личный чат',group:'Группа',channel:'Канал'}[activeRoom.type];
  const other = activeRoom.type === 'direct' ? activeRoom.room_members.find(m => m.user_id !== user.id)?.profiles : null;
  $('#chat-subtitle').textContent = activeRoom.type === 'direct'
    ? (other?.username ? `@${other.username} · ${kind}` : kind)
    : `${kind} · участников: ${count}`;
  const avatarMarkup = activeRoom.type === 'channel' ? '♬' : avatarContents(other, activeRoom.displayName);
  if ($('#chat-avatar').innerHTML !== avatarMarkup) $('#chat-avatar').innerHTML = avatarMarkup;
  $('#chat-avatar').className = `avatar ${activeRoom.type}`;
  $('#chat-avatar').style.background = other ? avatarColor(other.avatar_color) : '';
  const myRole = activeRoom.room_members.find(m => m.user_id === user.id)?.role;
  const community = communities.find(c => c.channels.includes(activeRoom.id));
  const topic=community ? channelDetailsByCommunity.get(community.id)?.topics.get(activeRoom.id) : '';
  if(topic) $('#chat-subtitle').textContent+=` · ${topic}`;
  const slowmode=community ? channelDetailsByCommunity.get(community.id)?.slowmodes?.get(activeRoom.id) : 0;if(slowmode)$('#chat-subtitle').textContent+=` · Медленный режим: ${slowmode} сек.`;
  $('#chat-subtitle').title=topic || '';
  $('#community-channel-settings-open').classList.toggle('hidden',!canManageCommunityChannels(community));
  $('#community-pins-open').classList.toggle('hidden',!community);
  const blockedDirect = activeRoom.type === 'direct' && directPermission.roomId === activeRoom.id && !directPermission.allowed;
  const timeoutUntil=community?.timeout_until && Date.parse(community.timeout_until)>Date.now() ? new Date(community.timeout_until) : null;
  const canWrite = !blockedDirect && !timeoutUntil && (!!community || activeRoom.type !== 'channel' || activeRoom.created_by === user.id || myRole === 'admin');
  $('#view-members').classList.toggle('hidden', activeRoom.type !== 'channel' || !!community);
  $('#invite-members').classList.toggle('hidden', activeRoom.type !== 'channel' || activeRoom.created_by !== user.id);
  const canDelete = activeRoom.type === 'direct' || (activeRoom.type === 'group' && activeRoom.created_by === user.id) || (!!community && canManageCommunityChannels(community));
  $('#delete-room').classList.toggle('hidden', !canDelete);
  $('#delete-room').title = community ? 'Удалить канал для всех' : 'Удалить переписку для всех';
  $('#delete-room').setAttribute('aria-label', $('#delete-room').title);
  $('#audio-call').classList.toggle('hidden', blockedDirect || !['direct','group'].includes(activeRoom.type)); $('#video-call').classList.toggle('hidden', blockedDirect || !['direct','group'].includes(activeRoom.type));
  $('#channel-notice').textContent = blockedDirect ? 'Личное общение недоступно. История переписки сохранена.' : timeoutUntil ? `Общение в этом сообществе ограничено до ${timeoutUntil.toLocaleString()}. История сохранена.` : 'В этом канале публиковать сообщения могут создатель и администраторы.';
  $('#message-form').classList.toggle('hidden', !canWrite); $('#channel-notice').classList.toggle('hidden', canWrite); updateScopeReadButton();
}
async function openRoom(id) {
  if (!rooms.some(r=>r.id===id)) return;
  if (activeRoom?.id !== id) { unreadPause=null;updateManualUnreadNotice();unreadDisplayedRoom=null; $('#jump-latest-messages').classList.add('hidden'); const restored=composerDrafts.get(id) || readSavedDraft(user?.id,id);if(restored)composerDrafts.set(id,restored);$('#message-input').value=restored?.text || ''; resizeComposer(); if($('#community-pins-dialog').open)$('#community-pins-dialog').close();if($('#history-search-dialog').open)$('#history-search-dialog').close();if($('#message-context-dialog').open)$('#message-context-dialog').close(); clearReply(); closeMessageSearch(); messagePageRoom=id; messagePageLimit=100; $('#load-older-messages').classList.add('hidden'); }
  activeRoom = rooms.find(r => r.id === id); if (!activeRoom) return;
  selectedCommunityId = communities.find(c => c.channels.includes(id))?.id || null;
  friendsViewOpen = false; $('#friends-view').classList.add('hidden');
  lastMessageRender = null; lastMessageContentKey = null; updateChatHeader(); renderRooms(); $('#empty-state').classList.add('hidden'); $('#chat').classList.remove('hidden'); $('#app').classList.add('chat-open');
  syncCallDock();
  $('#messages').innerHTML = '<div class="list-empty">Загрузка сообщений...</div>';
  await Promise.all([loadMessages(id),refreshDirectPermission(id).catch(console.error)]);
}
function subscribeReactions() {
  if (reactionChannel || !client || !user) return;
  reactionChannel = client.channel('message-reactions-' + user.id)
    .on('postgres_changes', {event:'*',schema:'public',table:'message_reactions'}, payload => { const id = payload.new?.message_id || payload.old?.message_id; if (activeRoom && (!id || currentMessages.some(m => m.id === id))) loadMessages(activeRoom.id).catch(console.error); }).subscribe();
}
async function loadReactionRows(messages) {
  const groups=[];for(let i=0;i<messages.length;i+=100)groups.push(messages.slice(i,i+100).map(m=>m.id));
  const results=await Promise.all(groups.map(ids=>client.from('message_reactions').select('message_id,user_id,emoji').in('message_id',ids)));
  const failure=results.find(result=>result.error);return failure || {data:results.flatMap(result=>result.data || [])};
}
// Пока запрос сохраняется, показываем локальное состояние поверх серверного снимка.
function reactionKey(roomId, messageId, emoji, userId) { return JSON.stringify([roomId,messageId,emoji,userId]); }
function mergePendingReactions(rows, roomId, userId) {
  const merged = rows.slice();
  for (const entry of pendingReactions.values()) {
    if (entry.roomId !== roomId || entry.userId !== userId) continue;
    const index = merged.findIndex(r => r.message_id === entry.messageId && r.user_id === userId && r.emoji === entry.emoji);
    if (entry.active && index === -1) merged.push({message_id:entry.messageId,user_id:userId,emoji:entry.emoji});
    if (!entry.active && index !== -1) merged.splice(index,1);
  }
  return merged;
}
function setReactionChip(messageId, emoji, active, waiting = false) {
  const message = [...$('#messages').querySelectorAll('.message')].find(el => el.dataset.messageId === messageId);
  if (!message) return;
  let container = message.querySelector('.message-reactions');
  let chip = container && [...container.querySelectorAll('.reaction')].find(el => el.dataset.emoji === emoji);
  const before = chip?.classList.contains('active') || false;
  const count = Number(chip?.dataset.count || 0) + (before === active ? 0 : active ? 1 : -1);
  if (count <= 0) { chip?.remove(); if (container && !container.children.length) container.remove(); return; }
  if (!container) { container = document.createElement('div'); container.className = 'message-reactions'; const actions = message.querySelector('.message-actions'); message.insertBefore(container,actions); }
  if (!chip) { chip = document.createElement('button'); chip.type = 'button'; chip.className = 'reaction'; chip.dataset.messageAction = 'reaction'; chip.dataset.id = messageId; chip.dataset.emoji = emoji; container.appendChild(chip); }
  chip.dataset.count = String(count); chip.classList.toggle('active',active); chip.classList.toggle('pending',waiting);
  chip.setAttribute('aria-busy',String(waiting)); chip.textContent = `${emoji} ${count}`;
}
async function toggleReactionInstant(roomId, messageId, emoji) {
  if (!['👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎'].includes(emoji) || !user) return;
  const userId = user.id, key = reactionKey(roomId,messageId,emoji,userId);
  if (pendingReactions.has(key)) return;
  const message = [...$('#messages').querySelectorAll('.message')].find(el => el.dataset.messageId === messageId);
  const chip = message && [...message.querySelectorAll('.reaction')].find(el => el.dataset.emoji === emoji);
  const previous = chip?.classList.contains('active') || false;
  const entry = {roomId,messageId,emoji,userId,active:!previous}; pendingReactions.set(key,entry);
  // Не позволяем запросу, начатому до нажатия, перезаписать новый вид.
  ++messageLoadVersion; lastMessageRender = null; setReactionChip(messageId,emoji,entry.active,true);
  try {
    const {data,error} = await client.rpc('toggle_message_reaction',{p_message_id:messageId,p_emoji:emoji});
    if (error) throw error;
    if (pendingReactions.get(key) !== entry) return;
    pendingReactions.delete(key);
    if (activeRoom?.id === roomId && user?.id === userId) {
      setReactionChip(messageId,emoji,typeof data === 'boolean' ? data : entry.active,false);
      await loadMessages(roomId);
    }
  } catch (error) {
    if (pendingReactions.get(key) === entry) {
      pendingReactions.delete(key);
      if (activeRoom?.id === roomId && user?.id === userId) {
        setReactionChip(messageId,emoji,previous,false);
        loadMessages(roomId).catch(console.error);
      }
      fail(error);
    } else if (user?.id === userId) console.error(error);
  }
}
// Обновляем сообщения по идентификатору и заменяем только изменившиеся части.
// Аватар и видео остаются в DOM при любых несвязанных обновлениях переписки.
function reconcileMessages(container, markup) {
  const template = document.createElement('template'); template.innerHTML = markup;
  const previous = new Map([...container.children].filter(el => el.classList.contains('message')).map(el => [el.dataset.messageId,el]));
  const wanted = new Set(); let position = container.firstElementChild;
  for (const fresh of [...template.content.children]) {
    let node = fresh;
    if (fresh.classList.contains('message')) {
      const id = fresh.dataset.messageId; wanted.add(id);
      const old = previous.get(id);
      if (old) {
        old.className = fresh.className;
        let childPosition = old.firstElementChild;
        for (const incoming of [...fresh.children]) {
          const name = incoming.classList[0];
          let child = [...old.children].find(el => el.classList.contains(name));
          if (child && child.outerHTML !== incoming.outerHTML) {
            if (child === childPosition) childPosition = incoming;
            child.replaceWith(incoming); child = incoming;
          }
          if (!child) child = incoming;
          if (child !== childPosition) old.insertBefore(child,childPosition);
          childPosition = child.nextElementSibling;
        }
        while (childPosition) { const next = childPosition.nextElementSibling; childPosition.remove(); childPosition = next; }
        node = old;
      }
    }
    if (node !== position) container.insertBefore(node,position);
    position = node.nextElementSibling;
  }
  for (const el of [...container.children]) if (el.classList.contains('message') ? !wanted.has(el.dataset.messageId) : el !== container.firstElementChild || wanted.size > 0) el.remove();
}
function clearReply() { replyMessage = null; $('#reply-bar').classList.add('hidden'); $('#reply-label').textContent = ''; }
async function loadMessages(roomId) {
  // Стилизация строк цитаты применяется только после экранирования пользовательского текста.
  const renderMessageText=value=>String(value || '').split('\n').map(line=>/^> ?/.test(line) ? `<span class="quoted-line">${escapeHTML(line)}</span>` : escapeHTML(line)).join('\n');
  const version = ++messageLoadVersion;
  if(typeof messagePageRoom!=='undefined' && messagePageRoom!==roomId){messagePageRoom=roomId;messagePageLimit=100;}
  const limit=typeof messagePageLimit==='undefined'?100:messagePageLimit;
  const modern='id,content,sender_id,created_at,file_path,file_name,file_type,reply_to,edited_at,profiles!sender_id(nickname,avatar_color,avatar_path)';
  const legacy='id,content,sender_id,created_at,file_path,file_name,file_type,profiles!sender_id(nickname,avatar_color,avatar_path)';
  const page=(columns,start)=>client.from('messages').select(columns).eq('room_id',roomId).order('created_at',{ascending:false}).order('id',{ascending:false}).range(start,start+99);
  let features=true,columns=modern,first=await page(columns,0);
  if(first.error && ['42703','PGRST204'].includes(first.error.code)){features=false;columns=legacy;first=await page(columns,0);}
  if(first.error)throw first.error;
  const pages=[first.data || []];
  if(pages[0].length===100 && limit>100){const rest=await Promise.all(Array.from({length:Math.ceil(limit/100)-1},(_,i)=>page(columns,(i+1)*100)));for(const result of rest){if(result.error)throw result.error;pages.push(result.data || []);}}
  const seen=new Set(),data=[];
  for(const item of pages.flat())if(!seen.has(item.id)){seen.add(item.id);data.push(item);}
  data.reverse();
  const more=pages[pages.length-1].length===100;
  if (!activeRoom || activeRoom.id !== roomId || version !== messageLoadVersion) return;
  const older=$('#load-older-messages'); if(older?.classList)older.classList.toggle('hidden',!more);
  // При первом открытии показываем текст сразу, не ожидая подписи файлов и реакции.
  if(lastMessageContentKey===null){
    const initialMarkup=data.length?data.map(m=>`<div class="message ${m.sender_id===user.id?'mine':''}" data-message-id="${escapeHTML(m.id)}"><button type="button" class="message-author-avatar" data-profile-id="${escapeHTML(m.sender_id)}" aria-label="Открыть профиль" style="background:${avatarColor(m.profiles?.avatar_color)}">${avatarContents(m.profiles,m.profiles?.nickname)}</button><div class="message-meta">${escapeHTML(m.profiles?.nickname || 'Пользователь')} <time>${formatTime(m.created_at)}</time></div><div class="bubble">${renderMessageText(m.content)}${m.file_path?' <small>Загрузка вложения…</small>':''}</div></div>`).join(''):'<div class="list-empty">Пока тихо. Начните разговор первым!</div>';
    const container=$('#messages');container.innerHTML=initialMarkup;container.scrollTop=container.scrollHeight;
  }
  const authors = new Map(data.filter(m => m.profiles?.avatar_path).map(m => [m.profiles.avatar_path,m.profiles]));
  if(typeof prefetchSignedUrls === 'function') await Promise.all([prefetchSignedUrls('profile-avatars',[...authors.keys()],avatarCache,avatarInFlight),prefetchSignedUrls('chat-files',data.map(m=>m.file_path),attachmentCache,attachmentInFlight)]);
  const [, attachments, reactionResult] = await Promise.all([
    Promise.all([...authors.values()].map(resolveAvatar)),
    Promise.all(data.map(m => m.file_path ? cachedSignedUrl('chat-files',m.file_path,attachmentCache,attachmentInFlight) : null)),
    features && data.length ? loadReactionRows(data) : Promise.resolve({data:[]})
  ]);
  for (const m of data) if (m.profiles?.avatar_path) m.profiles.avatar_url = authors.get(m.profiles.avatar_path)?.avatar_url;
  if (reactionResult.error) { console.warn(reactionResult.error); features = false; }
  if (!activeRoom || activeRoom.id !== roomId || version !== messageLoadVersion) return;
  currentMessages = data; messageFeaturesAvailable = features; if (features && data.length) subscribeReactions();
  const reactions = mergePendingReactions(reactionResult.data || [],roomId,user.id).sort((a,b) => `${a.message_id}:${a.emoji}:${a.user_id}`.localeCompare(`${b.message_id}:${b.emoji}:${b.user_id}`));
  const pinManager=typeof communities!=='undefined' && communities.some(c=>c.channels.includes(roomId) && c.can_manage_pins===true),messageManager=typeof communities!=='undefined' && communities.some(c=>c.channels.includes(roomId) && c.can_manage_messages===true);
  const byId = new Map(data.map(m => [m.id,m])), reactionByMessage = new Map();
  for (const reaction of reactions) { if (!reactionByMessage.has(reaction.message_id)) reactionByMessage.set(reaction.message_id,[]); reactionByMessage.get(reaction.message_id).push(reaction); }
  const markUnreadLabel=typeof window!=='undefined' ? (window.VsteI18n?.t('Пометить непрочитанным отсюда') || 'Пометить непрочитанным отсюда') : 'Пометить непрочитанным отсюда';
  const contentKey = JSON.stringify([roomId,data,attachments,features,pinManager,messageManager,markUnreadLabel,profile?.nickname,profile?.avatar_url,profile?.avatar_color,typeof appPreferences==='undefined' || appPreferences.showImagePreviews]);
  const renderKey = JSON.stringify([contentKey,reactions]);
  if (lastMessageRender === renderKey) { if (typeof applyMessageSearch === 'function') applyMessageSearch(); if(typeof onUnreadMessagesRendered==='function')onUnreadMessagesRendered(roomId); return; }
  const container = $('#messages'), nearBottom = container.scrollHeight - container.scrollTop - container.clientHeight < 120;
  const countsFor = m => ['👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎'].map(emoji => { const items = (reactionByMessage.get(m.id) || []).filter(r => r.emoji === emoji); return items.length ? `<button type="button" class="reaction ${items.some(r => r.user_id === user.id) ? 'active' : ''} ${pendingReactions.has(reactionKey(roomId,m.id,emoji,user.id)) ? 'pending' : ''}" data-message-action="reaction" data-id="${escapeHTML(m.id)}" data-emoji="${emoji}" data-count="${items.length}" aria-busy="${pendingReactions.has(reactionKey(roomId,m.id,emoji,user.id))}">${emoji} ${items.length}</button>` : ''; }).join('');
  if (lastMessageContentKey === contentKey) {
    // При обновлении только реакций не пересоздаём аватары и медиа в сообщениях.
    const nodes = new Map([...container.querySelectorAll('.message')].map(el => [el.dataset.messageId,el]));
    for (const m of data) {
      const message = nodes.get(m.id); if (!message) continue;
      const counts = countsFor(m); let reactionsEl = message.querySelector('.message-reactions');
      if (!counts) { reactionsEl?.remove(); continue; }
      if (!reactionsEl) { reactionsEl = document.createElement('div'); reactionsEl.className = 'message-reactions'; message.insertBefore(reactionsEl,message.querySelector('.message-actions')); }
      if (reactionsEl.innerHTML !== counts) reactionsEl.innerHTML = counts;
    }
    lastMessageRender = renderKey;
    if (typeof applyMessageSearch === 'function') applyMessageSearch();
    if(typeof onUnreadMessagesRendered==='function')onUnreadMessagesRendered(roomId);return;
  }
  const markup = data.length ? data.map((m, index) => {
    const parent = m.reply_to && byId.get(m.reply_to);
    const reply = parent ? `<div class="message-reply">↪ ${escapeHTML(parent.profiles?.nickname || 'Участник')}: ${escapeHTML((parent.content || parent.file_name || 'Вложение').slice(0,120))}</div>` : '';
    const counts = countsFor(m);
    const actions = features ? `<div class="message-actions"><button type="button" data-message-action="reply" data-id="${escapeHTML(m.id)}" title="Ответить" aria-label="Ответить">↩</button><button type="button" data-message-action="quote" data-id="${escapeHTML(m.id)}" title="Цитировать текст" aria-label="Цитировать текст">❞</button><button type="button" data-message-action="copy" data-id="${escapeHTML(m.id)}" title="Копировать текст" aria-label="Копировать текст">⧉</button><button type="button" data-message-action="mark-unread" data-id="${escapeHTML(m.id)}" title="${escapeHTML(markUnreadLabel)}" aria-label="${escapeHTML(markUnreadLabel)}">◉</button>${['👍','❤️','😂','🎉','😍','😮','😢','😡','🔥','👏','🙏','👎'].map(emoji => `<button type="button" data-message-action="reaction" data-id="${escapeHTML(m.id)}" data-emoji="${emoji}" title="Реакция ${emoji}">${emoji}</button>`).join('')}${pinManager ? `<button type="button" data-message-action="pin" data-id="${escapeHTML(m.id)}" title="Закрепить сообщение" aria-label="Закрепить сообщение">📌</button>` : ''}${m.sender_id === user.id && m.content ? `<button type="button" data-message-action="edit" data-id="${escapeHTML(m.id)}" title="Изменить" aria-label="Изменить">✎</button>` : ''}${m.sender_id === user.id || messageManager ? `<button type="button" class="delete-message" data-message-action="delete" data-id="${escapeHTML(m.id)}" title="Удалить сообщение" aria-label="Удалить сообщение">🗑</button>` : ''}</div>` : '';
    const author = m.sender_id === user.id ? profile : m.profiles;
    return `<div class="message ${m.sender_id === user.id ? 'mine' : ''}" data-message-id="${escapeHTML(m.id)}"><button type="button" class="message-author-avatar" data-profile-id="${escapeHTML(m.sender_id)}" aria-label="Открыть профиль" style="background:${avatarColor(author?.avatar_color)}">${avatarContents(author, author?.nickname || 'Участник')}</button>${reply}<div class="message-meta">${escapeHTML(m.sender_id === user.id ? (profile?.nickname || 'Вы') : (m.profiles?.nickname || 'Пользователь'))} <time>${formatTime(m.created_at)}</time></div><div class="bubble">${renderMessageText(m.file_path && /^image\/(jpeg|png|gif|webp|avif)$/i.test(m.file_type || '') && m.content === '📎 Файл' ? '' : m.content)}${m.file_path ? renderAttachment(m, attachments[index]) : ''}${m.edited_at ? ' <small class="edited-label">(изменено)</small>' : ''}</div>${counts ? `<div class="message-reactions">${counts}</div>` : ''}${actions}</div>`;
  }).join('') : '<div class="list-empty">Пока тихо. Начните разговор первым!</div>';
  if (lastMessageContentKey !== null) reconcileMessages(container,markup); else container.innerHTML = markup;
  lastMessageRender = renderKey; lastMessageContentKey = contentKey;
  if (typeof applyMessageSearch === 'function') applyMessageSearch();
  if (nearBottom) container.scrollTop = container.scrollHeight;
  if(typeof onUnreadMessagesRendered==='function')onUnreadMessagesRendered(roomId);
}

async function findUsers() {
  const query = $('#user-search').value.trim();
  if (!query) { $('#user-results').innerHTML = ''; return; }
  const data = await searchProfiles(query);
  if ($('#user-search').value.trim() !== query) return;
  const direct = $('#room-type').value === 'direct';
  const available = data.filter(p => !selectedUsers.some(s => s.id === p.id) && (!direct || friends.some(f => f.id === p.id && f.status === 'friend')));
  $('#user-results').innerHTML = available.length ? available.map(p => `<button type="button" class="user-option" data-id="${p.id}" data-name="${escapeHTML(p.nickname)}"><span class="avatar" style="background:${avatarColor(p.avatar_color)}">${avatarContents(p, p.nickname)}</span><span class="user-option-text">${escapeHTML(p.nickname)}<small>${escapeHTML(p.username ? '@' + p.username : 'Без username')}</small></span></button>`).join('') : `<div class="list-empty">${direct ? 'Друг не найден. Сначала отправьте заявку в друзья.' : 'Пользователи не найдены'}</div>`;
}
function renderSelected() { $('#selected-users').innerHTML = selectedUsers.map(p => `<button type="button" class="selected-chip" data-id="${p.id}">${escapeHTML(p.nickname)} ×</button>`).join(''); }
function openDialog() { selectedUsers = []; renderSelected(); $('#room-form').reset(); $('#user-results').innerHTML = ''; updateRoomType(); $('#room-dialog').showModal(); }
function updateRoomType() { const direct = $('#room-type').value === 'direct'; $('#room-name-label').classList.toggle('hidden', direct); $('#room-name').required = !direct; $('#modal-hint').textContent = direct ? 'Выберите друга. Новые личные чаты доступны только после принятия заявки.' : 'Выберите участников из зарегистрированных пользователей. Добавить их можно при создании.'; if (direct) selectedUsers = selectedUsers.filter(p => friends.some(f => f.id === p.id && f.status === 'friend')).slice(0,1); renderSelected(); }

document.querySelectorAll('[data-auth]').forEach(button => button.addEventListener('click', () => {
  authMode = button.dataset.auth; document.querySelectorAll('[data-auth]').forEach(b => b.classList.toggle('active', b === button));
  $('#nickname-label').classList.toggle('hidden', authMode !== 'signup'); $('#nickname').required = authMode === 'signup'; $('#username-label').classList.toggle('hidden', authMode !== 'signup'); $('#username').required = authMode === 'signup'; $('#auth-submit').innerHTML = `${escapeHTML(window.VsteI18n?.t(authMode === 'signup' ? 'Создать аккаунт' : 'Войти') || (authMode === 'signup' ? 'Создать аккаунт' : 'Войти'))} <span>→</span>`;
}));
document.addEventListener('vste-language-changed', () => { const button=$('#auth-submit'); button.innerHTML=`${escapeHTML(window.VsteI18n?.t(authMode === 'signup' ? 'Создать аккаунт' : 'Войти') || 'Войти')} <span>→</span>`; });
$('#auth-form').addEventListener('submit', async e => {
  e.preventDefault(); if (!client) return notify('Сначала укажите ключи Supabase в app.js');
  const button = $('#auth-submit'); setBusy(button, true);
  try {
    const email = $('#email').value.trim(), password = $('#password').value;
    if (authMode === 'signup') {
      const nickname = $('#nickname').value.trim(); if (nickname.length < 2) throw new Error('Никнейм должен содержать не менее 2 символов');
      const username = $('#username').value.trim().toLowerCase(); if (!/^[a-z0-9_]{3,24}$/.test(username)) throw new Error('Имя пользователя: 3–24 латинские буквы, цифры или _.');
      const {data, error} = await client.auth.signUp({email, password, options:{data:{nickname,username}}}); if (error) { if (/database error saving new user/i.test(error.message)) throw new Error('Не удалось создать аккаунт. Возможно, это имя пользователя уже занято.'); throw error; }
      if (!data.session) notify('Проверьте почту и подтвердите регистрацию, затем войдите.');
    } else { const {error} = await client.auth.signInWithPassword({email,password}); if (error) throw error; }
  } catch (error) { fail(error); } finally { setBusy(button, false); }
});
$('#logout').addEventListener('click', async () => { const {error} = await client.auth.signOut(); if (error) fail(error); });
$('#new-room').addEventListener('click', openDialog); $('#empty-create').addEventListener('click', openDialog);
$('#close-dialog').addEventListener('click', () => $('#room-dialog').close());
$('#room-type').addEventListener('change', updateRoomType);
$('#user-search').addEventListener('input', () => { clearTimeout(searchTimer); searchTimer = setTimeout(() => findUsers().catch(fail), 250); });
$('#user-results').addEventListener('click', e => { const button = e.target.closest('[data-id]'); if (!button) return; if ($('#room-type').value === 'direct') selectedUsers = []; selectedUsers.push({id:button.dataset.id,nickname:button.dataset.name}); renderSelected(); $('#user-search').value = ''; $('#user-results').innerHTML = ''; });
$('#selected-users').addEventListener('click', e => { const button = e.target.closest('[data-id]'); if (!button) return; selectedUsers = selectedUsers.filter(p => p.id !== button.dataset.id); renderSelected(); });
$('#room-form').addEventListener('submit', async e => {
  e.preventDefault(); const button = e.submitter;
  if ($('#room-type').value === 'direct' && (!friendsAvailable || selectedUsers.length !== 1 || !friends.some(f => f.id === selectedUsers[0].id && f.status === 'friend'))) return notify(friendsAvailable ? 'Для нового личного чата выберите друга.' : 'Сначала обновите базу через setup_all.sql.');
  setBusy(button, true);
  try { const {data, error} = await client.rpc('create_room', {p_type:$('#room-type').value,p_name:$('#room-name').value.trim(),p_members:selectedUsers.map(p => p.id)}); if (error) throw error; $('#room-dialog').close(); await loadRooms(); await openRoom(data); } catch (error) { fail(error); } finally { setBusy(button, false); }
});
// Друзья: состояние хранится на сервере, без публичного доступа к чужим заявкам.
function subscribeFriends() {
  if (friendsChannel || !client || !user) return;
  friendsChannel = client.channel('friendships-' + user.id)
    .on('postgres_changes',{event:'INSERT',schema:'public',table:'friendship_events',filter:`recipient_id=eq.${user.id}`},() => {
      clearTimeout(friendsRefreshTimer); friendsRefreshTimer = setTimeout(() => { loadFriends().catch(console.error); loadBlocks().catch(console.error); refreshContactPermissions().catch(console.error); },200);
    }).subscribe();
}
async function loadFriends() {
  if (!user) return;
  const uid = user.id, version = ++friendsVersion;
  const {data,error} = await client.rpc('list_friendships');
  if (error && !['PGRST202','42883'].includes(error.code)) throw error;
  const result = error ? [] : (data || []);
  if (!user || user.id !== uid || version !== friendsVersion) return;
  for(const person of result){const cached=avatarCache.get(person.avatar_path);if(cached?.until>Date.now())person.avatar_url=cached.url;}
  friends = result; friendsAvailable = !error;
  if (friendsAvailable) subscribeFriends();
  renderFriends();
  prefetchSignedUrls('profile-avatars',result.map(p=>p.avatar_path),avatarCache,avatarInFlight).then(()=>Promise.all(result.map(resolveAvatar))).then(()=>{if(user?.id===uid && version===friendsVersion)renderFriends();}).catch(console.error);
}
function renderFriends() {
  const incoming = friends.filter(f => f.status === 'incoming').length;
  const total = friends.filter(f => f.status === 'friend').length;
  $('#friends-badge').textContent = incoming; $('#friends-badge').classList.toggle('hidden', !incoming);
  $('#incoming-count').textContent = incoming ? String(incoming) : ''; $('#friends-count').textContent = String(total);
  $('#friends-open').classList.toggle('active',friendsViewOpen);
  document.querySelectorAll('[data-friends-tab]').forEach(button => { const active = button.dataset.friendsTab === friendsTab; button.classList.toggle('active',active); button.setAttribute('aria-pressed',String(active)); });
  $('#friends-add-panel').classList.toggle('hidden',friendsTab !== 'add');
  $('#friends-list-panel').classList.toggle('hidden',friendsTab === 'add');
  const notice = $('#friends-notice'); notice.classList.toggle('hidden',friendsAvailable);
  notice.textContent = friendsAvailable ? '' : 'Для друзей необходимо выполнить обновлённый setup_all.sql в Supabase и обновить страницу.';
  if (!friendsAvailable || friendsTab === 'add') { $('#friends-list').replaceChildren(); return; }
  const type = {friends:'friend',incoming:'incoming',outgoing:'outgoing'}[friendsTab] || 'friend';
  const list = friends.filter(f => f.status === type);
  $('#friends-list-title').textContent = ({friends:'ВСЕ ДРУЗЬЯ',incoming:'ВХОДЯЩИЕ ЗАЯВКИ',outgoing:'ИСХОДЯЩИЕ ЗАЯВКИ'})[friendsTab] + ' — ' + list.length;
  const markup = list.length ? list.map(f => {
    const name = escapeHTML(f.nickname || 'Пользователь'), id = escapeHTML(f.id);
    const actions = f.status === 'friend'
      ? `<button type="button" class="friend-action" data-friend-action="message" data-id="${id}" title="Написать" aria-label="Написать ${name}">✉</button><button type="button" class="friend-action danger" data-friend-action="remove" data-id="${id}" title="Удалить из друзей" aria-label="Удалить из друзей ${name}">×</button>`
      : f.status === 'incoming'
        ? `<button type="button" class="friend-action accept" data-friend-action="accept" data-id="${id}" title="Принять заявку" aria-label="Принять заявку ${name}">✓</button><button type="button" class="friend-action danger" data-friend-action="decline" data-id="${id}" title="Отклонить заявку" aria-label="Отклонить заявку ${name}">×</button>`
        : `<button type="button" class="friend-action danger" data-friend-action="cancel" data-id="${id}" title="Отменить заявку" aria-label="Отменить заявку ${name}">×</button>`;
    const status = {friend:'Друг',incoming:'Входящая заявка',outgoing:'Заявка отправлена'}[f.status];
    return `<div class="friend-row" data-friend-id="${id}"><button type="button" class="avatar friend-avatar" data-profile-id="${id}" aria-label="Открыть профиль" style="background:${avatarColor(f.avatar_color)}">${avatarContents(f,f.nickname)}</button><span class="friend-info"><strong>${name}</strong><small>${escapeHTML(f.username ? '@' + f.username : status)} · ${status}</small></span><span class="friend-actions">${actions}</span></div>`;
  }).join('') : `<div class="friends-empty">${friendsTab === 'friends' ? 'Здесь появятся твои друзья.' : friendsTab === 'incoming' ? 'Входящих заявок пока нет.' : 'Нет отправленных заявок.'}</div>`;
  // Сохраняем существующие фотографии при обновлении статусов и счётчиков.
  const container = $('#friends-list'), template = document.createElement('template'); template.innerHTML = markup;
  const existing = new Map([...container.querySelectorAll(':scope > .friend-row')].map(row => [row.dataset.friendId,row]));
  const wanted = new Set(); let position = container.firstElementChild;
  for (const fresh of [...template.content.children]) {
    let node = fresh;
    if (fresh.classList.contains('friend-row')) {
      const id = fresh.dataset.friendId; wanted.add(id); const old = existing.get(id);
      if (old) {
        for (const name of ['friend-avatar','friend-info','friend-actions']) {
          const before = old.querySelector('.' + name), after = fresh.querySelector('.' + name);
          if (before.outerHTML !== after.outerHTML) before.replaceWith(after);
        }
        node = old;
      }
    }
    if (node !== position) container.insertBefore(node,position);
    position = node.nextElementSibling;
  }
  for (const row of [...container.children]) if (row.classList.contains('friend-row') ? !wanted.has(row.dataset.friendId) : row !== container.firstElementChild || wanted.size > 0) row.remove();
}
function openFriendsView(tab = friendsTab) {
  if($('#community-pins-dialog').open)$('#community-pins-dialog').close();
  if($('#history-search-dialog').open)$('#history-search-dialog').close();
  if($('#message-context-dialog').open)$('#message-context-dialog').close();
  friendsTab = tab; friendsViewOpen = true; selectedCommunityId = null; activeRoom = null; ++messageLoadVersion; clearReply();
  $('#chat').classList.add('hidden'); $('#empty-state').classList.add('hidden'); $('#friends-view').classList.remove('hidden'); $('#app').classList.add('chat-open');
  renderRooms(); renderFriends(); syncCallDock(); if (user) loadFriends().catch(console.error);
}
$('#friends-open').addEventListener('click',() => openFriendsView('friends'));
$('#friends-back').addEventListener('click',() => { $('#app').classList.remove('chat-open'); syncCallDock(); });
$('.friends-tabs').addEventListener('click',e => { const button = e.target.closest('[data-friends-tab]'); if (!button) return; friendsTab = button.dataset.friendsTab; renderFriends(); });
$('#friend-add-form').addEventListener('submit', async e => {
  e.preventDefault(); if (!friendsAvailable) return notify('Сначала выполните обновлённый setup_all.sql в Supabase.');
  const input = $('#friend-username'), name = input.value.trim(), button = e.submitter; if (!name) return; setBusy(button,true);
  try {
    const {error} = await client.rpc('send_friend_request_by_username',{p_username:name}); if (error) throw error;
    if (input.value.trim() === name) input.value = ''; await loadFriends(); friendsTab = 'outgoing'; renderFriends(); notify('Заявка в друзья отправлена.');
  } catch (error) { fail(error); } finally { setBusy(button,false); }
});
$('#friends-list').addEventListener('click', async e => {
  const button = e.target.closest('[data-friend-action]'); if (!button) return;
  const friend = friends.find(f => f.id === button.dataset.id); if (!friend) return;
  const action = button.dataset.friendAction;
  if (action === 'remove' && !window.confirm(`Удалить ${friend.nickname || 'пользователя'} из друзей? Существующая переписка сохранится.`)) return;
  setBusy(button,true);
  try {
    if (action === 'message') {
      if (friend.status !== 'friend') return;
      const {data,error} = await client.rpc('create_room',{p_type:'direct',p_name:'',p_members:[friend.id]}); if (error) throw error;
      await loadRooms(); await openRoom(data); return;
    }
    const result = action === 'accept' || action === 'decline'
      ? await client.rpc('respond_friend_request',{p_target:friend.id,p_accept:action === 'accept'})
      : await client.rpc('remove_friendship',{p_target:friend.id});
    if (result.error) throw result.error;
    await loadFriends(); notify(({accept:'Заявка принята.',decline:'Заявка отклонена.',cancel:'Заявка отменена.',remove:'Пользователь удалён из друзей.'})[action]);
  } catch (error) { fail(error); } finally { setBusy(button,false); }
});
$('#room-list').addEventListener('click', e => { const button = e.target.closest('[data-id]'); if (button) openRoom(button.dataset.id).catch(fail); });
function setRoomFilter(value) {
  filter = value;
  document.querySelectorAll('[data-filter]').forEach(b => { const active = b.dataset.filter === value; b.classList.toggle('active', active); b.setAttribute('aria-pressed', String(active)); });
  document.querySelectorAll('[data-rail-filter]').forEach(b => { const active = b.dataset.railFilter === value; b.classList.toggle('active', active); b.setAttribute('aria-pressed', String(active)); });
  renderRooms();
}
$('#filters').addEventListener('click', e => { const button = e.target.closest('[data-filter]'); if (button) setRoomFilter(button.dataset.filter); });
$('.rail').addEventListener('click', e => {
  const communityButton = e.target.closest('[data-community-id]');
  if (communityButton) {
    if(selectedCommunityId!==communityButton.dataset.communityId){for(const id of ['#community-pins-dialog','#history-search-dialog','#message-context-dialog'])if($(id).open)$(id).close();}
    selectedCommunityId = communityButton.dataset.communityId; friendsViewOpen = false; $('#friends-view').classList.add('hidden');
    refreshVisibleVoiceRoster().catch(console.error);
    const community = communities.find(c => c.id === selectedCommunityId);
    const roomId = community?.channels.find(id => rooms.some(room => room.id === id));
    if (roomId) openRoom(roomId).catch(fail); else { activeRoom = null; $('#messages').replaceChildren(); $('#chat').classList.add('hidden'); $('#empty-state').classList.remove('hidden'); renderRooms(); $('#app').classList.remove('chat-open'); syncCallDock(); }
    return;
  }
  const filterButton = e.target.closest('[data-rail-filter]');
  if (filterButton) { selectedCommunityId = null; setRoomFilter(filterButton.dataset.railFilter); openFriendsView(); }
});
$('#search').addEventListener('input', renderRooms);
// Поиск выполняется локально только среди сообщений открытого чата; текст запроса не отправляется.
function applyMessageSearch() {
  const bar=$('#message-search-bar'), field=$('#message-search-input'); if (!bar || !field) return;
  const query=bar.classList.contains('hidden')?'':field.value.trim().toLocaleLowerCase();
  const byId=new Map(currentMessages.map(m=>[m.id,m]));let count=0;
  for(const node of $('#messages').querySelectorAll('.message')) { const m=byId.get(node.dataset.messageId),matched=!query || !!m && [m.content,m.file_name,m.profiles?.nickname].some(value=>String(value||'').toLocaleLowerCase().includes(query)); node.classList.toggle('hidden',!matched);if(matched)count++; }
  $('#message-search-count').textContent=query ? String(count) : '';
}
function closeMessageSearch() { $('#message-search-bar').classList.add('hidden');$('#message-search-input').value='';applyMessageSearch(); }
$('#search-messages-open').addEventListener('click',()=>{$('#message-search-bar').classList.remove('hidden');$('#message-search-input').focus();applyMessageSearch();});
$('#message-search-close').addEventListener('click',closeMessageSearch);
$('#message-search-input').addEventListener('input',applyMessageSearch);
$('#message-search-input').addEventListener('keydown',e=>{if(e.key==='Escape'){e.preventDefault();closeMessageSearch();$('#search-messages-open').focus();}});
// Ограниченный просмотр контекста открывает старые сообщения без подгрузки всей переписки.
let messageContextView=null,messageContextVersion=0;
async function showMessageContext(roomId,messageId){
 const uid=user?.id;if(!uid || !roomId || !messageId || activeRoom?.id!==roomId)return;
 const context={roomId,messageId,userId:uid,epoch:mediaCacheEpoch},version=++messageContextVersion;messageContextView=context;
 $('#message-context-list').textContent='Загрузка…';if(!$('#message-context-dialog').open)$('#message-context-dialog').showModal();
 try{
  const {data,error}=await client.rpc('get_room_message_context',{p_room_id:roomId,p_message_id:messageId});
  if(messageContextView!==context || messageContextVersion!==version || !$('#message-context-dialog').open || user?.id!==uid || mediaCacheEpoch!==context.epoch || activeRoom?.id!==roomId)return;
  if(error)throw error;
  $('#message-context-list').innerHTML=(data||[]).map(m=>`<article class="message-context-item ${m.id===messageId?'message-context-target':''}" data-context-id="${escapeHTML(m.id)}"><strong>${escapeHTML(m.author || 'Участник')}</strong><time>${escapeHTML(formatTime(m.created_at))}</time><p>${escapeHTML(m.content || m.file_name || 'Вложение')}</p>${m.file_name && m.content==='📎 Файл'?`<small>${escapeHTML(m.file_name)}</small>`:''}${m.edited_at?' <small>(изменено)</small>':''}</article>`).join('') || '<p class="modal-hint">Сообщение не найдено.</p>';
  const target=[...$('#message-context-list').querySelectorAll('[data-context-id]')].find(el=>el.dataset.contextId===messageId);target?.scrollIntoView?.({block:'center'});
 }catch(error){if(messageContextView===context && messageContextVersion===version && user?.id===uid && mediaCacheEpoch===context.epoch){$('#message-context-list').textContent='Не удалось загрузить сообщение.';if(['PGRST202','42883'].includes(error.code))notify('Для просмотра истории выполните актуальный setup_all.sql.');else fail(error);}}
}
$('#message-context-close').addEventListener('click',()=>$('#message-context-dialog').close());
$('#message-context-dialog').addEventListener('close',()=>{messageContextView=null;++messageContextVersion;$('#message-context-list').replaceChildren();});
// Серверный поиск запускается отдельно от локального фильтра и не скачивает всю историю.
let historySearchContext=null,historySearchVersion=0;
function currentHistorySearch(context){return !!context && historySearchContext===context && $('#history-search-dialog').open && user?.id===context.userId && mediaCacheEpoch===context.epoch && activeRoom?.id===context.roomId;}
function renderHistorySearch(context){
 $('#history-search-results').innerHTML=context.items.map(m=>`<article class="history-search-result"><strong>${escapeHTML(m.author || 'Участник')}</strong><time>${escapeHTML(formatTime(m.created_at))}</time><p>${escapeHTML(m.content || m.file_name || 'Вложение')}</p>${m.file_name && m.content==='📎 Файл'?`<small>${escapeHTML(m.file_name)}</small>`:''}<button type="button" class="member-action" data-history-jump="${escapeHTML(m.id)}">Показать в чате</button></article>`).join('');
 $('#history-search-status').textContent=context.items.length?`Найдено: ${context.items.length}${context.hasMore?' · есть ещё результаты':''}`:'Ничего не найдено.';
 $('#history-search-more').classList.toggle('hidden',!context.hasMore);
}
async function runHistorySearch(context,reset){
 if(!currentHistorySearch(context) || context.busy)return;
 const query=$('#history-search-query').value.trim();if(query.length<2 || query.length>100)return notify('Введите от 2 до 100 символов для поиска.');
 if(!reset && (query!==context.query || !context.hasMore || !context.cursor))return;
 if(reset){context.query=query;context.items=[];context.cursor=null;context.hasMore=false;$('#history-search-results').replaceChildren();$('#history-search-more').classList.add('hidden');}
 const version=++historySearchVersion,cursor=reset?null:context.cursor;context.busy=true;setBusy($('#history-search-submit'),true);setBusy($('#history-search-more'),true);$('#history-search-status').textContent='Поиск…';
 try{
  const {data,error}=await client.rpc('search_room_messages',{p_room_id:context.roomId,p_query:query,p_before_created_at:cursor?.created_at || null,p_before_id:cursor?.id || null});
  if(!currentHistorySearch(context) || version!==historySearchVersion || $('#history-search-query').value.trim()!==query)return;
  if(error)throw error;const rows=Array.isArray(data?.items)?data.items:[],seen=new Set(context.items.map(m=>m.id));for(const row of rows)if(row?.id && !seen.has(row.id)){seen.add(row.id);context.items.push(row);}
  context.cursor=rows.length?rows[rows.length-1]:null;context.hasMore=!!data?.has_more && !!context.cursor;renderHistorySearch(context);
 }catch(error){if(currentHistorySearch(context) && version===historySearchVersion){$('#history-search-status').textContent='Не удалось выполнить поиск.';if(['PGRST202','42883'].includes(error.code))notify('Для поиска по истории выполните актуальный setup_all.sql.');else fail(error);}}
 finally{if(historySearchContext===context){context.busy=false;setBusy($('#history-search-submit'),false);setBusy($('#history-search-more'),false);}}
}
$('#history-search-open').addEventListener('click',()=>{
 const roomId=activeRoom?.id,uid=user?.id;if(!roomId || !uid)return;const context={roomId,userId:uid,epoch:mediaCacheEpoch,query:'',items:[],cursor:null,hasMore:false,busy:false};historySearchContext=context;++historySearchVersion;
 $('#history-search-query').value=$('#message-search-input').value.trim().slice(0,100);$('#history-search-results').replaceChildren();$('#history-search-status').textContent='';$('#history-search-more').classList.add('hidden');setBusy($('#history-search-submit'),false);setBusy($('#history-search-more'),false);if(!$('#history-search-dialog').open)$('#history-search-dialog').showModal();$('#history-search-query').focus();
});
$('#history-search-close').addEventListener('click',()=>$('#history-search-dialog').close());
$('#history-search-dialog').addEventListener('close',()=>{historySearchContext=null;++historySearchVersion;$('#history-search-results').replaceChildren();$('#history-search-query').value='';});
$('#history-search-query').addEventListener('input',()=>{++historySearchVersion;const context=historySearchContext;if(context){context.query='';context.items=[];context.cursor=null;context.hasMore=false;}$('#history-search-results').replaceChildren();$('#history-search-status').textContent='';$('#history-search-more').classList.add('hidden');});
$('#history-search-form').addEventListener('submit',e=>{e.preventDefault();runHistorySearch(historySearchContext,true);});
$('#history-search-more').addEventListener('click',()=>runHistorySearch(historySearchContext,false));
$('#history-search-results').addEventListener('click',async e=>{const context=historySearchContext,button=e.target.closest('[data-history-jump]');if(!button || !currentHistorySearch(context))return;const id=button.dataset.historyJump,node=[...$('#messages').querySelectorAll('.message')].find(el=>el.dataset.messageId===id);$('#history-search-dialog').close();closeMessageSearch();if(node)node.scrollIntoView({behavior:'smooth',block:'center'});else await showMessageContext(context.roomId,id);});


$('#back').addEventListener('click', () => { $('#app').classList.remove('chat-open'); syncCallDock(); });
// По умолчанию черновики находятся только в памяти. Локальное хранение включается отдельно для аккаунта.
const composerDrafts = new Map();let draftSequence=0,draftStorageWarningShown=false;
function draftSettingsKey(uid){return 'vste-drafts-enabled:'+encodeURIComponent(uid);}
function draftStoragePrefix(uid){return 'vste-draft-v1:'+encodeURIComponent(uid)+':';}
function draftStorageKey(uid,roomId){return draftStoragePrefix(uid)+encodeURIComponent(roomId);}
function draftsPersisted(uid){try{return !!uid && localStorage.getItem(draftSettingsKey(uid))==='1';}catch(_){return false;}}
function newComposerDraft(text){return {text,revision:Date.now().toString(36)+'-'+(++draftSequence).toString(36)+'-'+Math.random().toString(36).slice(2)};}
function readSavedDraft(uid,roomId){if(!uid || !roomId || !draftsPersisted(uid))return null;try{const value=JSON.parse(localStorage.getItem(draftStorageKey(uid,roomId)) || 'null');return value && typeof value.text==='string' && value.text.length>0 && value.text.length<=4000 && typeof value.revision==='string' && value.revision.length>0 && value.revision.length<=128 ? {text:value.text,revision:value.revision}:null;}catch(_){return null;}}
function draftStorageWarning(){if(!draftStorageWarningShown){draftStorageWarningShown=true;notify('Не удалось сохранить черновик в браузере. Он доступен только в этой вкладке.');}}
function saveDraftLocally(uid,roomId,draft){if(!draftsPersisted(uid))return true;try{localStorage.setItem(draftStorageKey(uid,roomId),JSON.stringify(draft));if(!draftsPersisted(uid))deleteSavedDraft(uid,roomId,draft);return true;}catch(_){draftStorageWarning();return false;}}
function deleteSavedDraft(uid,roomId,draft){if(!uid || !roomId || !draft?.revision)return;try{const key=draftStorageKey(uid,roomId),value=JSON.parse(localStorage.getItem(key) || 'null');if(value?.revision===draft.revision)localStorage.removeItem(key);}catch(_){draftStorageWarning();}}
function clearSavedDrafts(uid){const prefix=draftStoragePrefix(uid),keys=[];for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i);if(key?.startsWith(prefix))keys.push(key);}for(const key of keys)localStorage.removeItem(key);}
function syncDraftSetting(){$('#persistent-drafts').checked=draftsPersisted(user?.id);}
function resizeComposer(){const input=$('#message-input');input.style.height='auto';input.style.height=Math.min(input.scrollHeight,160)+'px';updateComposerCounter();}
$('#persistent-drafts').addEventListener('change',()=>{
 const uid=user?.id,control=$('#persistent-drafts');if(!uid){control.checked=false;return;}draftStorageWarningShown=false;
 try{if(control.checked){localStorage.setItem(draftSettingsKey(uid),'1');let ok=true;for(const [roomId,draft] of composerDrafts)if(!saveDraftLocally(uid,roomId,draft))ok=false;if(ok)notify('Черновики сохраняются в этом браузере.');}
 else{localStorage.removeItem(draftSettingsKey(uid));clearSavedDrafts(uid);notify('Сохранённые черновики удалены с этого устройства.');}}
 catch(_){syncDraftSetting();notify('Не удалось изменить хранение черновиков: проверьте доступ браузера к хранилищу.');}
});
$('#clear-persistent-drafts').addEventListener('click',()=>{const uid=user?.id;if(!uid || !window.confirm('Удалить сохранённые черновики этого аккаунта с устройства? Черновики, открытые в памяти вкладок, останутся.'))return;try{clearSavedDrafts(uid);notify('Сохранённые черновики удалены.');}catch(_){notify('Не удалось удалить сохранённые черновики из браузера.');}});
window.addEventListener('storage',event=>{if(user?.id && (event.key===null || event.key===draftSettingsKey(user.id)))syncDraftSetting();});
$('#message-input').addEventListener('input',()=>{if(!user || !activeRoom)return;const text=$('#message-input').value,roomId=activeRoom.id,previous=composerDrafts.get(roomId);if(text){const draft=newComposerDraft(text);composerDrafts.set(roomId,draft);saveDraftLocally(user.id,roomId,draft);}else{composerDrafts.delete(roomId);deleteSavedDraft(user.id,roomId,previous);}resizeComposer();});
$('#message-input').addEventListener('keydown',e=>{
 if(e.key!=='Enter' || e.shiftKey || e.altKey || e.isComposing || e.keyCode===229)return;
 const send=appPreferences.sendMode==='enter' || e.ctrlKey || e.metaKey;if(!send)return;e.preventDefault();if(e.repeat)return;
 const form=$('#message-form'),button=form.querySelector('button[type="submit"]');if(!button.disabled && !form.classList.contains('hidden'))form.requestSubmit(button);
});
$('#message-form').addEventListener('submit', async e => {
  e.preventDefault();const input=$('#message-input'),raw=input.value,content=raw.trim(),roomId=activeRoom?.id,uid=user?.id,epoch=mediaCacheEpoch,button=e.submitter || $('#message-form').querySelector('button[type="submit"]');if(!content || !roomId || !uid || !button || button.disabled || $('#message-form').classList.contains('hidden'))return;
  let draft=composerDrafts.get(roomId);if(!draft || draft.text!==raw){draft=newComposerDraft(raw);composerDrafts.set(roomId,draft);saveDraftLocally(uid,roomId,draft);}const reply=replyMessage?.roomId===roomId ? replyMessage : null;setBusy(button,true);
  try {
    const payload={room_id:roomId,sender_id:uid,content};if(reply)payload.reply_to=reply.id;
    const {error}=await client.from('messages').insert(payload);if(error)throw error;
    if(user?.id!==uid || mediaCacheEpoch!==epoch)return;
    if(composerDrafts.get(roomId)===draft){composerDrafts.delete(roomId);deleteSavedDraft(uid,roomId,draft);if(activeRoom?.id===roomId && input.value===raw){input.value='';resizeComposer();}}
    if(reply && replyMessage===reply && activeRoom?.id===roomId)clearReply();
    await Promise.all([activeRoom?.id===roomId ? loadMessages(roomId) : Promise.resolve(),loadRooms()]).catch(console.error);
    if(user?.id===uid && mediaCacheEpoch===epoch && activeRoom?.id===roomId)$('#messages').scrollTop=$('#messages').scrollHeight;
  } catch(error){if(user?.id===uid && mediaCacheEpoch===epoch)fail(error);}finally{setBusy(button,false);if(user?.id===uid && mediaCacheEpoch===epoch && activeRoom?.id===roomId)input.focus();}
});
$('#load-older-messages').addEventListener('click',async()=>{
 const button=$('#load-older-messages'),roomId=activeRoom?.id;if(!roomId || button.disabled)return;
 const container=$('#messages'),oldHeight=container.scrollHeight,oldTop=container.scrollTop,previous=messagePageLimit;
 messagePageLimit+=100;setBusy(button,true);
 try{await loadMessages(roomId);if(activeRoom?.id===roomId)container.scrollTop=oldTop+(container.scrollHeight-oldHeight);}catch(error){if(activeRoom?.id===roomId)messagePageLimit=previous;fail(error);}finally{setBusy(button,false);}
});
let pinDialogContext=null,pinDialogVersion=0;
async function loadCommunityPins(context){
 const version=++pinDialogVersion, {data,error}=await client.rpc('list_community_pinned_messages',{p_room_id:context.roomId});
 if(version!==pinDialogVersion || pinDialogContext!==context || !$('#community-pins-dialog').open || user?.id!==context.userId || mediaCacheEpoch!==context.epoch || activeRoom?.id!==context.roomId)return;
 if(error)throw error;
 const community=communities.find(c=>c.id===context.communityId && c.channels.includes(context.roomId));if(!community){$('#community-pins-list').textContent='Канал больше недоступен.';return;}
 $('#community-pins-list').innerHTML=(data||[]).map(m=>`<article class="community-pin"><strong>${escapeHTML(m.author || 'Участник')}</strong><time>${escapeHTML(formatTime(m.created_at))}</time><p>${escapeHTML(m.content || m.file_name || 'Вложение')}</p>${m.file_name && m.content==='📎 Файл'?`<small>${escapeHTML(m.file_name)}</small>`:''}<div><button type="button" class="member-action" data-pin-jump="${escapeHTML(m.id)}">Показать в чате</button>${community.can_manage_pins===true?`<button type="button" class="member-action danger" data-pin-remove="${escapeHTML(m.id)}">Открепить</button>`:''}</div></article>`).join('') || '<p class="modal-hint">Закреплённых сообщений пока нет.</p>';
}
$('#community-pins-open').addEventListener('click',async()=>{
 const roomId=activeRoom?.id,uid=user?.id,community=communities.find(c=>c.channels.includes(roomId)),button=$('#community-pins-open');if(!roomId || !uid || !community || button.disabled)return;
 const context={roomId,userId:uid,epoch:mediaCacheEpoch,communityId:community.id};pinDialogContext=context;$('#community-pins-list').textContent='Загрузка…';if(!$('#community-pins-dialog').open)$('#community-pins-dialog').showModal();setBusy(button,true);
 try{await loadCommunityPins(context);}catch(error){if(pinDialogContext===context && user?.id===uid && mediaCacheEpoch===context.epoch){$('#community-pins-list').textContent='Не удалось загрузить закреплённые сообщения.';if(['PGRST202','42883'].includes(error.code))notify('Для закреплений выполните актуальный setup_all.sql.');else fail(error);}}finally{setBusy(button,false);}
});
$('#community-pins-close').addEventListener('click',()=>$('#community-pins-dialog').close());
$('#community-pins-dialog').addEventListener('close',()=>{pinDialogContext=null;++pinDialogVersion;$('#community-pins-list').replaceChildren();});
$('#community-pins-list').addEventListener('click',async e=>{
 const context=pinDialogContext,button=e.target.closest('[data-pin-jump],[data-pin-remove]');if(!context || !button || button.disabled || user?.id!==context.userId || mediaCacheEpoch!==context.epoch || activeRoom?.id!==context.roomId)return;
 if(button.dataset.pinJump){const id=button.dataset.pinJump,node=[...$('#messages').querySelectorAll('.message')].find(el=>el.dataset.messageId===id);$('#community-pins-dialog').close();closeMessageSearch();if(node)node.scrollIntoView({behavior:'smooth',block:'center'});else await showMessageContext(context.roomId,id);return;}
 const community=communities.find(c=>c.id===context.communityId && c.channels.includes(context.roomId));if(!community || community.can_manage_pins!==true || !window.confirm('Открепить сообщение? Само сообщение останется в чате.'))return;
 if(pinDialogContext!==context || user?.id!==context.userId || mediaCacheEpoch!==context.epoch || activeRoom?.id!==context.roomId || !communities.some(c=>c.id===context.communityId && c.can_manage_pins===true && c.channels.includes(context.roomId)))return;
 setBusy(button,true);try{const {error}=await client.rpc('set_community_message_pin',{p_room_id:context.roomId,p_message_id:button.dataset.pinRemove,p_pinned:false});if(error)throw error;if(pinDialogContext===context && user?.id===context.userId && mediaCacheEpoch===context.epoch && activeRoom?.id===context.roomId)await loadCommunityPins(context);}catch(error){if(pinDialogContext===context && user?.id===context.userId && mediaCacheEpoch===context.epoch)fail(error);}finally{setBusy(button,false);}
});
$('#cancel-reply').addEventListener('click', clearReply);
$('#messages').addEventListener('click', async e => {
  const button = e.target.closest('[data-message-action]'), roomId = activeRoom?.id; if (!button || !roomId) return;
  const message = currentMessages.find(m => m.id === button.dataset.id); if (!message) return;
  if (button.dataset.messageAction === 'reply') {
    if ($('#message-form').classList.contains('hidden')) return notify('В этом канале вы не можете писать.');
    replyMessage = {id:message.id,roomId}; $('#reply-label').textContent = `Ответ: ${message.profiles?.nickname || 'Участник'} · ${(message.content || message.file_name || 'Вложение').slice(0,80)}`; $('#reply-bar').classList.remove('hidden'); $('#message-input').focus(); return;
  }
  if (button.dataset.messageAction === 'copy' || button.dataset.messageAction === 'quote') {
    const text=message.file_path && message.content==='📎 Файл' ? (message.file_name || 'Вложение') : message.content;
    if(typeof text!=='string' || !text)return notify('Текст сообщения недоступен.');
    if(button.dataset.messageAction === 'copy') {
      const uid=user?.id,epoch=mediaCacheEpoch;if(!uid || button.disabled)return;button.disabled=true;
      try{if(!navigator.clipboard?.writeText)throw new Error('Копирование недоступно: выделите текст вручную.');await navigator.clipboard.writeText(text);if(user?.id===uid && mediaCacheEpoch===epoch && activeRoom?.id===roomId)notify('Текст скопирован.');}
      catch(error){if(user?.id===uid && mediaCacheEpoch===epoch && activeRoom?.id===roomId)notify(error?.message || 'Не удалось скопировать текст.');}finally{button.disabled=false;}return;
    }
    if($('#message-form').classList.contains('hidden'))return notify('В этом канале вы не можете писать.');
    const input=$('#message-input'),start=input.selectionStart ?? input.value.length,end=input.selectionEnd ?? start;
    const quote=text.split('\n').map(line=>'> '+line).join('\n'),prefix=start>0 && input.value[start-1]!=='\n'?'\n':'',suffix='\n';
    const insert=prefix+quote+suffix;if(input.value.length-(end-start)+insert.length>input.maxLength)return notify('Цитата не помещается в сообщение. Сократите черновик или скопируйте часть текста.');
    input.setRangeText(insert,start,end,'end');input.dispatchEvent(new Event('input',{bubbles:true}));input.focus();return;
  }
  if (button.dataset.messageAction === 'mark-unread') return markMessageUnread(roomId,message.id,button);
  if (button.dataset.messageAction === 'reaction') return toggleReactionInstant(roomId,message.id,button.dataset.emoji);
  let result;
  try {
    if (button.dataset.messageAction === 'pin') {
      const uid=user?.id,epoch=mediaCacheEpoch,community=communities.find(c=>c.channels.includes(roomId));if(!uid || !community || community.can_manage_pins!==true || button.disabled)return;
      if(!window.confirm('Закрепить сообщение для участников этого канала?'))return;
      if(user?.id!==uid || mediaCacheEpoch!==epoch || activeRoom?.id!==roomId || !communities.some(c=>c.id===community.id && c.can_manage_pins===true && c.channels.includes(roomId)))return;
      button.disabled=true;try{const {data,error}=await client.rpc('set_community_message_pin',{p_room_id:roomId,p_message_id:message.id,p_pinned:true});if(error)throw error;if(user?.id===uid && mediaCacheEpoch===epoch && activeRoom?.id===roomId)notify(data?'Сообщение закреплено.':'Сообщение уже закреплено.');}finally{button.disabled=false;}return;
    }
    if (button.dataset.messageAction === 'delete') {
      const uid=user?.id,epoch=mediaCacheEpoch,own=message.sender_id===uid,community=communities.find(c=>c.channels.includes(roomId));
      if (!uid || button.disabled || (!own && (!community || community.can_manage_messages!==true))) return;
      if (!window.confirm((own?'Удалить сообщение для всех?':'Удалить чужое сообщение для всех участников?') + ' Это нельзя отменить.' + (message.file_path ? ' Сам файл останется в хранилище и потребует отдельной очистки.' : ''))) return;
      if(user?.id!==uid || mediaCacheEpoch!==epoch || activeRoom?.id!==roomId || !currentMessages.some(m=>m.id===message.id) || (!own && !communities.some(c=>c.id===community.id && c.can_manage_messages===true && c.channels.includes(roomId))))return;
      button.disabled = true;
      try {
        result = own ? await client.rpc('delete_own_message',{p_message_id:message.id}) : await client.rpc('moderate_delete_community_message',{p_room_id:roomId,p_message_id:message.id});
        if (result.error) throw result.error;
        if(user?.id!==uid || mediaCacheEpoch!==epoch)return;
        if (replyMessage?.id === message.id && replyMessage.roomId === roomId) clearReply();
        if (activeRoom?.id === roomId) await loadMessages(roomId);
        if(user?.id===uid && mediaCacheEpoch===epoch)await loadRooms();
      } catch(error) { if(user?.id===uid && mediaCacheEpoch===epoch){if(['PGRST202','42883'].includes(error.code))notify('Для управления сообщениями выполните актуальный setup_all.sql.');else fail(error);} } finally { button.disabled = false; }
      return;
    }
    if (button.dataset.messageAction === 'edit') {
      if (message.sender_id !== user?.id || typeof message.content !== 'string') return;
      messageEditContext={roomId,messageId:message.id,userId:user.id,epoch:mediaCacheEpoch,original:message.content,editedAt:message.edited_at || null};
      $('#message-edit-content').value=message.content;$('#message-edit-error').textContent='';if(!$('#message-edit-dialog').open)$('#message-edit-dialog').showModal();$('#message-edit-content').focus();return;
    }
    if (result?.error) throw result.error;
    if (activeRoom?.id === roomId) await loadMessages(roomId);
  } catch (error) { fail(error); }
});
document.addEventListener('keydown', e => { if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); $('#search').focus(); } });
let messageEditContext=null;
$('#message-edit-close').addEventListener('click',()=>$('#message-edit-dialog').close());
$('#message-edit-dialog').addEventListener('close',()=>{messageEditContext=null;$('#message-edit-content').value='';$('#message-edit-error').textContent='';});
$('#message-edit-form').addEventListener('submit',async e=>{
 e.preventDefault();const context=messageEditContext,button=e.submitter;if(!context || !button || button.disabled || user?.id!==context.userId || mediaCacheEpoch!==context.epoch || activeRoom?.id!==context.roomId)return;
 const content=$('#message-edit-content').value.trim();if(!content || content.length>4000){$('#message-edit-error').textContent='Введите сообщение длиной до 4000 символов.';return;}if(content===context.original){$('#message-edit-dialog').close();return;}
 setBusy(button,true);$('#message-edit-content').readOnly=true;$('#message-edit-error').textContent='';try{
  const {data,error}=await client.rpc('edit_message_if_unchanged',{p_message_id:context.messageId,p_content:content,p_expected_content:context.original,p_expected_edited_at:context.editedAt});
  if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch || messageEditContext!==context)return;
  if(error)throw error;
  if(!data){$('#message-edit-error').textContent='Сообщение изменилось, было удалено или доступ утрачен. Скопируйте свой текст и откройте сообщение заново.';return;}
  if($('#message-edit-dialog').open)$('#message-edit-dialog').close();if(activeRoom?.id===context.roomId)await loadMessages(context.roomId);if(user?.id===context.userId && mediaCacheEpoch===context.epoch)loadRooms().catch(console.error);
 }catch(error){if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch || messageEditContext!==context)return;$('#message-edit-error').textContent=['PGRST202','42883'].includes(error.code)?'Обновите базу: выполните актуальный setup_all.sql. Текст сохранён в этом окне.':(error?.message || 'Не удалось сохранить сообщение.');}finally{setBusy(button,false);$('#message-edit-content').readOnly=false;}
});



// Никнейм виден в чатах, а уникальное имя пользователя помогает находить аккаунт.
function applyProfile() {
  $('#profile-name').textContent = profile.nickname;
  const avatar = avatarContents(profile, profile.nickname);
  if ($('#profile-avatar').innerHTML !== avatar) $('#profile-avatar').innerHTML = avatar;
  $('#profile-avatar').style.background = avatarColor(profile.avatar_color);
  document.documentElement.style.setProperty('--accent', themeColor(profile.accent_color));
}
async function searchProfiles(query) {
  const nicknameQuery = query.replace(/[\\%_]/g, '\\$&');
  const handleQuery = query.replace(/^@/, '').replace(/[\\%_]/g, '\\$&');
  if (!handleQuery) return [];
  const [names, handles] = await Promise.all([
    client.from('profiles').select('id,nickname,username,avatar_color,avatar_path').neq('id', user.id).ilike('nickname', `%${nicknameQuery}%`).limit(30),
    client.from('profiles').select('id,nickname,username,avatar_color,avatar_path').neq('id', user.id).ilike('username', `%${handleQuery}%`).limit(30)
  ]);
  if (names.error) throw names.error; if (handles.error) throw handles.error;
  const result = [...new Map([...names.data, ...handles.data].map(p => [p.id, p])).values()].slice(0, 30);
  await Promise.all(result.map(resolveAvatar)); return result;
}
let avatarFile = null, avatarPreviewUrl = null, removeAvatar = false;
let cropImage = null, cropX = 0, cropY = 0, cropPointer = null, cropGeneration = 0, cropLoading = false;
function clearAvatarPreview() {
  cropGeneration++; if (avatarPreviewUrl) URL.revokeObjectURL(avatarPreviewUrl);
  avatarPreviewUrl = null; avatarFile = null; cropImage = null; cropX = 0; cropY = 0; cropPointer = null; cropLoading = false; removeAvatar = false;
  $('#avatar-editor').classList.add('hidden'); $('#avatar-zoom').value = '1';
}
function cropGeometry(size) {
  const zoom = Number($('#avatar-zoom').value);
  const scale = Math.max(size / cropImage.naturalWidth, size / cropImage.naturalHeight) * zoom;
  const width = cropImage.naturalWidth * scale, height = cropImage.naturalHeight * scale;
  const multiplier = size / 320;
  return { width, height, x:(size - width) / 2 + cropX * multiplier, y:(size - height) / 2 + cropY * multiplier };
}
function drawAvatarCrop() {
  if (!cropImage) return;
  const canvas = $('#avatar-crop'), ctx = canvas.getContext('2d');
  const zoom = Number($('#avatar-zoom').value);
  const scale = Math.max(320 / cropImage.naturalWidth, 320 / cropImage.naturalHeight) * zoom;
  const maxX = Math.max(0, (cropImage.naturalWidth * scale - 320) / 2);
  const maxY = Math.max(0, (cropImage.naturalHeight * scale - 320) / 2);
  cropX = Math.max(-maxX, Math.min(maxX, cropX)); cropY = Math.max(-maxY, Math.min(maxY, cropY));
  const g = cropGeometry(320); ctx.clearRect(0, 0, 320, 320); ctx.drawImage(cropImage, g.x, g.y, g.width, g.height);
  updateProfilePreview();
}
async function croppedAvatarBlob() {
  if (!cropImage) throw new Error('Не удалось обработать фотографию. Выберите её ещё раз.');
  const canvas = document.createElement('canvas'); canvas.width = 512; canvas.height = 512;
  const g = cropGeometry(512); canvas.getContext('2d').drawImage(cropImage, g.x, g.y, g.width, g.height);
  const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
  if (!blob) throw new Error('Не удалось сохранить фотографию. Попробуйте другой файл.');
  if (blob.size > 3 * 1024 * 1024) throw new Error('Обработанное фото слишком большое. Выберите другое.');
  return blob;
}
let profileBannerFile=null, profileBannerPreviewUrl=null, profileBannerRemove=false;
function clearProfileBannerPreview(){if(profileBannerPreviewUrl)URL.revokeObjectURL(profileBannerPreviewUrl);profileBannerPreviewUrl=null;profileBannerFile=null;profileBannerRemove=false;}
function updateProfileBannerPreview(){paintBanner($('#profile-banner-preview'),$('#profile-banner').value,profileBannerPreviewUrl || (!profileBannerRemove ? profile?.banner_url : null));}
$('#profile-banner-file').addEventListener('change',e=>{const file=e.target.files[0];e.target.value='';if(!file)return;if(!validBannerFile(file))return notify('Выберите JPG, PNG, WebP или GIF размером до 5 МБ.');clearProfileBannerPreview();profileBannerFile=file;profileBannerPreviewUrl=URL.createObjectURL(file);updateProfileBannerPreview();});
$('#profile-banner-remove').addEventListener('click',()=>{clearProfileBannerPreview();profileBannerRemove=true;updateProfileBannerPreview();});
$('#profile-banner').addEventListener('input',updateProfileBannerPreview);
function updateProfilePreview() {
  const name = $('#profile-nickname').value.trim() || 'Ваш никнейм';
  const handle = $('#profile-username').value.trim().toLowerCase();
  $('#preview-name').textContent = name; $('#preview-username').textContent = usernameLabel(handle);
  const status=$('#profile-status').value.trim(), pronouns=$('#profile-pronouns').value.trim();
  $('#profile-live-status').textContent=status; $('#profile-live-status').classList.toggle('hidden',!status); $('#profile-live-pronouns').textContent=pronouns;
  $('#profile-live-bio').textContent=$('#profile-bio').value.trim() || 'Пока ничего не написано.';
  $('#profile-live-created').textContent=formatProfileDate(profile?.created_at);
  const preview = cropImage ? $('#avatar-crop').toDataURL('image/png') : (!removeAvatar ? profile?.avatar_url : null);
  $('#preview-avatar').innerHTML = preview ? `<img src="${escapeHTML(preview)}" alt="">` : escapeHTML(initial(name));
  $('#preview-avatar').style.background = avatarColor(profile.avatar_color);
}
async function openSettings(tab = 'appearance') {
  if (!profile) return;
  if (tab === 'profile') {
    await Promise.all([resolveAvatar(profile),resolveBanner(profile)]);
    clearAvatarPreview(); clearProfileBannerPreview(); $('#avatar-file').value = '';
    $('#profile-nickname').value = profile.nickname; $('#profile-username').value = profile.username || '';
    $('#profile-bio').value = profile.bio || ''; $('#profile-status').value=profile.status_text || ''; $('#profile-pronouns').value=profile.pronouns || ''; $('#profile-banner').value = validColor(profile.banner_color || '#59233c');
    updateProfilePreview(); updateProfileBannerPreview();
  } else $('#accent-color').value = themeColor(profile.accent_color);
  $('#profile-dialog').classList.toggle('profile-editor-mode',tab === 'profile');
  $('#profile-dialog').setAttribute('aria-label',tab === 'profile' ? 'Редактирование профиля' : 'Настройки сайта');
  showSettingsTab(tab); if (!$('#profile-dialog').open) $('#profile-dialog').showModal();
}
$('#close-profile').addEventListener('click', () => $('#profile-dialog').close());
$('#profile-dialog').addEventListener('close', () => { clearAvatarPreview(); clearProfileBannerPreview(); });
$('#avatar-file').addEventListener('change', e => {
  const file = e.target.files[0]; e.target.value = ''; if (!file) return;
  if (!['image/jpeg','image/png','image/webp','image/gif'].includes(file.type)) return notify('Выберите изображение JPG, PNG, WebP или GIF.');
  if (file.size > 3 * 1024 * 1024) return notify('Размер фото не должен превышать 3 МБ.');
  clearAvatarPreview(); const generation = cropGeneration; cropLoading = true;
  const url = URL.createObjectURL(file); avatarPreviewUrl = url;
  const image = new Image();
  image.onload = () => {
    if (generation !== cropGeneration) return;
    cropLoading = false; cropImage = image; avatarFile = file; removeAvatar = false;
    $('#avatar-editor').classList.remove('hidden'); drawAvatarCrop();
  };
  image.onerror = () => { if (generation !== cropGeneration) return; clearAvatarPreview(); updateProfilePreview(); notify('Не удалось открыть изображение. Выберите другой файл.'); };
  image.src = url;
});
$('#remove-avatar').addEventListener('click', () => { clearAvatarPreview(); removeAvatar = true; updateProfilePreview(); });
$('#avatar-zoom').addEventListener('input', drawAvatarCrop);
$('#avatar-crop').addEventListener('pointerdown', e => {
  if (!cropImage || cropPointer) return; e.preventDefault();
  cropPointer = {id:e.pointerId,x:e.clientX,y:e.clientY}; e.currentTarget.setPointerCapture(e.pointerId);
});
$('#avatar-crop').addEventListener('pointermove', e => {
  if (!cropPointer || cropPointer.id !== e.pointerId) return;
  const scale = 320 / e.currentTarget.getBoundingClientRect().width;
  cropX += (e.clientX - cropPointer.x) * scale; cropY += (e.clientY - cropPointer.y) * scale;
  cropPointer.x = e.clientX; cropPointer.y = e.clientY; drawAvatarCrop();
});
function releaseCropPointer(e) { if (cropPointer?.id === e.pointerId) cropPointer = null; }
$('#avatar-crop').addEventListener('pointerup', releaseCropPointer);
$('#avatar-crop').addEventListener('pointercancel', releaseCropPointer);
$('#avatar-crop').addEventListener('lostpointercapture', releaseCropPointer);
$('#avatar-crop').addEventListener('keydown', e => {
  if (!cropImage || !['ArrowLeft','ArrowRight','ArrowUp','ArrowDown'].includes(e.key)) return;
  e.preventDefault(); const amount = e.shiftKey ? 20 : 5;
  if (e.key === 'ArrowLeft') cropX -= amount; if (e.key === 'ArrowRight') cropX += amount;
  if (e.key === 'ArrowUp') cropY -= amount; if (e.key === 'ArrowDown') cropY += amount;
  drawAvatarCrop();
});
['#profile-nickname','#profile-username','#profile-bio','#profile-status','#profile-pronouns'].forEach(id => $(id).addEventListener('input', updateProfilePreview));
$('#profile-form').addEventListener('submit', async e => {
  e.preventDefault(); if (cropLoading) return notify('Подождите, пока загрузится фотография.');
  const button = e.submitter; const nickname = $('#profile-nickname').value.trim();
  const username = $('#profile-username').value.trim().toLowerCase();
  if (nickname.length < 2) return notify('Никнейм должен содержать не менее 2 символов.');
  if (!/^[a-z0-9_]{3,24}$/.test(username)) return notify('Имя пользователя: 3–24 латинские буквы, цифры или _.');
  setBusy(button, true);
  let uploadedPath = null, saved = false;
  const previousPath = profile.avatar_path, previousBannerPath=profile.banner_path, uid = user.id, bannerFile=profileBannerFile, removeBanner=profileBannerRemove;
  const bio=$('#profile-bio').value.trim(), statusText=$('#profile-status').value.trim(), pronouns=$('#profile-pronouns').value.trim(), bannerColor=validColor($('#profile-banner').value), savedAvatarColor=validColor(profile.avatar_color), savedAccentColor=validColor(profile.accent_color);
  try {
    let banner_path=removeBanner ? null : previousBannerPath || null;
    if (bannerFile) { const bannerPath=`${uid}/${crypto.randomUUID()}`; const result=await client.storage.from('profile-banners').upload(bannerPath,bannerFile,{contentType:bannerFile.type,upsert:false}); if(result.error) throw result.error; banner_path=bannerPath; }
    if (!user || user.id!==uid) throw new Error('Сеанс изменился. Попробуйте снова.');
    let avatar_path = removeAvatar ? null : previousPath;
    if (avatarFile) {
      uploadedPath = `${user.id}/${crypto.randomUUID()}`;
      const blob = await croppedAvatarBlob();
      const {error} = await client.storage.from('profile-avatars').upload(uploadedPath, blob, {contentType:'image/png'});
      if (error) { uploadedPath = null; throw error; }
      avatar_path = uploadedPath;
    }
    if (!user || user.id!==uid) throw new Error('Сеанс изменился. Попробуйте снова.');
    const {data, error} = await client.from('profiles').update({nickname, username, avatar_path, banner_path, bio, status_text:statusText, pronouns, banner_color:bannerColor, avatar_color:savedAvatarColor, accent_color:savedAccentColor}).eq('id', uid).select().single();
    if (error) { if (error.code === '23505') throw new Error('Это имя пользователя уже занято. Выберите другое.'); if (['42703','PGRST204'].includes(error.code)) throw new Error('Для новых полей профиля выполните обновлённый setup_all.sql в Supabase.'); throw error; }
    saved = true; profile = data; await Promise.all([resolveAvatar(profile),resolveBanner(profile)]); applyProfile(); $('#profile-dialog').close();
    if (previousPath && previousPath !== avatar_path) { avatarCache.delete(previousPath); await client.storage.from('profile-avatars').remove([previousPath]); }
    await loadRooms(); notify('Профиль обновлён.');
  } catch (error) { if (uploadedPath && !saved) await client.storage.from('profile-avatars').remove([uploadedPath]); fail(error); } finally { setBusy(button, false); }
});

// Участники и права администраторов; все проверки повторяются в базе.
function renderMembers() {
  const room = activeRoom;
  if (!room || room.type !== 'channel') return;
  const owner = room.created_by === user.id;
  const admin = room.room_members.find(m => m.user_id === user.id)?.role === 'admin';
  const members = [...room.room_members].sort((a, b) => {
    const rank = m => m.user_id === room.created_by ? 0 : m.role === 'admin' ? 1 : 2;
    return rank(a) - rank(b) || (a.profiles?.nickname || '').localeCompare(b.profiles?.nickname || '', 'ru');
  });
  $('#members-list').innerHTML = members.map(m => {
    const name = escapeHTML(m.profiles?.nickname || 'Пользователь');
    const isOwner = m.user_id === room.created_by, isAdmin = m.role === 'admin';
    const role = isOwner ? 'Создатель' : isAdmin ? 'Администратор' : 'Участник';
    const roleButton = owner && !isOwner ? `<button class="member-action" data-action="role" data-id="${m.user_id}" data-admin="${isAdmin}">${isAdmin ? 'Снять админа' : 'Сделать админом'}</button>` : '';
    const removeButton = !isOwner && m.user_id !== user.id && (owner || (admin && !isAdmin)) ? `<button class="member-action danger" data-action="remove" data-id="${m.user_id}">Удалить</button>` : '';
    return `<div class="member-row"><span class="avatar" style="background:${avatarColor(m.profiles?.avatar_color)}">${avatarContents(m.profiles, m.profiles?.nickname)}</span><div class="member-info"><strong>${name}</strong><small>${role}${m.profiles?.username ? ' · @' + escapeHTML(m.profiles.username) : ''}</small></div><div class="member-actions">${roleButton}${removeButton}</div></div>`;
  }).join('');
}
$('#view-members').addEventListener('click', () => { if (!activeRoom || activeRoom.type !== 'channel') return; renderMembers(); $('#members-dialog').showModal(); });
$('#close-members').addEventListener('click', () => $('#members-dialog').close());
$('#members-list').addEventListener('click', async e => {
  const button = e.target.closest('[data-action]'), roomId = activeRoom?.id;
  if (!button || !roomId) return;
  const member = activeRoom.room_members.find(m => m.user_id === button.dataset.id); if (!member) return;
  const name = member.profiles?.nickname || 'пользователя';
  const remove = button.dataset.action === 'remove';
  if (remove && !window.confirm(`Удалить ${name} из канала?`)) return;
  setBusy(button, true);
  try {
    const result = remove
      ? await client.rpc('remove_channel_member', {p_room_id:roomId, p_user_id:member.user_id})
      : await client.rpc('set_channel_admin', {p_room_id:roomId, p_user_id:member.user_id, p_is_admin:button.dataset.admin !== 'true'});
    if (result.error) throw result.error;
    await loadRooms();
    if (activeRoom?.id === roomId && $('#members-dialog').open) renderMembers();
    notify(remove ? 'Участник удалён из канала.' : 'Права участника изменены.');
  } catch (error) { fail(error); } finally { setBusy(button, false); }
});
document.addEventListener('visibilitychange', () => { if (!document.hidden && user) loadRooms().catch(console.error); });

// Приглашение доступно только создателю канала; те же права проверяет RPC.
let inviteRoomId = null, inviteSelection = [], inviteSearchTimer;
function renderInviteSelection() {
  $('#invite-selected').innerHTML = inviteSelection.map(p => `<button type="button" class="selected-chip" data-id="${p.id}">${escapeHTML(p.nickname)} ×</button>`).join('');
}
async function findInviteUsers() {
  const query = $('#invite-search').value.trim(), roomId = inviteRoomId;
  if (!query || !roomId) { $('#invite-results').innerHTML = ''; return; }
  const data = await searchProfiles(query);
  if (!$('#invite-dialog').open || inviteRoomId !== roomId || $('#invite-search').value.trim() !== query) return;
  const room = rooms.find(r => r.id === roomId);
  const members = new Set((room?.room_members || []).map(m => m.user_id));
  const available = data.filter(p => !members.has(p.id) && !inviteSelection.some(s => s.id === p.id));
  $('#invite-results').innerHTML = available.length ? available.map(p => `<button type="button" class="user-option" data-id="${p.id}" data-name="${escapeHTML(p.nickname)}"><span class="avatar" style="background:${avatarColor(p.avatar_color)}">${avatarContents(p, p.nickname)}</span><span class="user-option-text">${escapeHTML(p.nickname)}<small>${escapeHTML(p.username ? '@' + p.username : 'Без username')}</small></span></button>`).join('') : '<div class="list-empty">Пользователи не найдены или уже добавлены</div>';
}
$('#invite-members').addEventListener('click', () => {
  if (!activeRoom || activeRoom.type !== 'channel' || activeRoom.created_by !== user.id) return;
  inviteRoomId = activeRoom.id; inviteSelection = []; renderInviteSelection();
  const isCommunity = communities.some(c => c.channels.includes(activeRoom.id));
  $('#invite-dialog .overline').textContent = isCommunity ? 'УЧАСТНИКИ СООБЩЕСТВА' : 'УЧАСТНИКИ КАНАЛА';
  $('#invite-dialog .modal-hint').textContent = isCommunity ? 'Участники получат доступ ко всем каналам сообщества. Не более 101 участника.' : 'Выберите зарегистрированных пользователей. В канале может быть до 101 участника, включая создателя.';
  $('#invite-dialog button[type=submit]').textContent = isCommunity ? 'Добавить в сообщество →' : 'Добавить в канал →';
  $('#invite-search').value = ''; $('#invite-results').innerHTML = ''; $('#invite-dialog').showModal();
});
$('#close-invite').addEventListener('click', () => $('#invite-dialog').close());
$('#invite-search').addEventListener('input', () => { clearTimeout(inviteSearchTimer); inviteSearchTimer = setTimeout(() => findInviteUsers().catch(fail), 250); });
$('#invite-results').addEventListener('click', e => {
  const button = e.target.closest('[data-id]'); if (!button) return;
  if (inviteSelection.length >= 100) return notify('Можно выбрать не более 100 пользователей.');
  if (!inviteSelection.some(p => p.id === button.dataset.id)) inviteSelection.push({id:button.dataset.id,nickname:button.dataset.name});
  renderInviteSelection(); $('#invite-search').value = ''; $('#invite-results').innerHTML = '';
});
$('#invite-selected').addEventListener('click', e => { const button = e.target.closest('[data-id]'); if (!button) return; inviteSelection = inviteSelection.filter(p => p.id !== button.dataset.id); renderInviteSelection(); });
$('#invite-form').addEventListener('submit', async e => {
  e.preventDefault(); if (!inviteSelection.length) return notify('Выберите хотя бы одного пользователя.');
  const button = e.submitter, roomId = inviteRoomId; setBusy(button, true);
  try {
    const community = communities.find(c => c.channels.includes(roomId));
    const {data, error} = community
      ? await client.rpc('add_community_members', {p_community_id:community.id, p_members:inviteSelection.map(p => p.id)})
      : await client.rpc('add_channel_members', {p_room_id:roomId, p_members:inviteSelection.map(p => p.id)});
    if (error) throw error;
    $('#invite-dialog').close(); await loadRooms(); notify(data ? `Участников добавлено: ${data}` : 'Эти пользователи уже состоят в канале.');
  } catch (error) { fail(error); } finally { setBusy(button, false); }
});

// Удаление необратимо и проверяется повторно на сервере.
$('#delete-room').addEventListener('click', async () => {
  const room = activeRoom,uid=user?.id,epoch=mediaCacheEpoch; if (!room || !uid) return;
  const community = communities.find(c => c.channels.includes(room.id));
  if(community && !canManageCommunityChannels(community,uid))return;
  const type = community ? 'канал' : room.type === 'group' ? 'группу' : 'личную переписку';
  if (!window.confirm(`Удалить ${type} «${room.displayName}» и все сообщения для всех участников? Это нельзя отменить. Файлы в хранилище останутся и потребуют отдельной очистки.`)) return;
  if(user?.id!==uid || mediaCacheEpoch!==epoch || activeRoom?.id!==room.id || (community && !communities.some(c=>c.id===community.id && canManageCommunityChannels(c,uid) && c.channels.includes(room.id))))return;
  const button = $('#delete-room'); setBusy(button, true);
  try {
    const {error} = await client.rpc(community ? 'delete_community_channel' : 'delete_conversation', {p_room_id:room.id});
    if (error) throw error;
    if(user?.id!==uid || mediaCacheEpoch!==epoch)return;
    if (call?.roomId === room.id) finishCall(false); if (groupCall?.roomId === room.id) finishGroupCall(false);
    if (activeRoom?.id === room.id) { activeRoom = null; $('#messages').replaceChildren(); $('#chat').classList.add('hidden'); $('#empty-state').classList.remove('hidden'); $('#app').classList.remove('chat-open'); syncCallDock(); }
    await loadRooms(); notify('Удалено для всех участников.');
  } catch (error) { fail(error); } finally { setBusy(button, false); }
});

let settingsCommunityId = null, communityIconFile = null, communityRemoveIcon = false, communityIconPreview = null, communityTraits = [], communityBannerFile = null, communityBannerPreviewUrl = null, communityBannerRemove = false;
function clearCommunityIconPreview() { if (communityIconPreview) URL.revokeObjectURL(communityIconPreview); communityIconPreview = null; }
function clearCommunityBannerPreview(){if(communityBannerPreviewUrl)URL.revokeObjectURL(communityBannerPreviewUrl);communityBannerPreviewUrl=null;communityBannerFile=null;communityBannerRemove=false;}
function showCommunitySettingsPreview(c) {
  const preview = $('#community-settings-preview');
  preview.innerHTML = communityIconPreview ? `<img src="${escapeHTML(communityIconPreview)}" alt="">` : !communityRemoveIcon && c?.avatar_url ? `<img src="${escapeHTML(c.avatar_url)}" alt="">` : escapeHTML(initial($('#community-settings-name').value));
  $('#community-preview-name').textContent=$('#community-settings-name').value.trim() || 'Название сообщества';
  $('#community-preview-description').textContent=$('#community-settings-description').value.trim() || 'Описание сообщества';
  paintBanner($('#community-preview-banner'),$('#community-banner-color').value,communityBannerPreviewUrl || (!communityBannerRemove ? c?.banner_url : null));
  $('#community-preview-traits').innerHTML=communityTraits.map(t=>`<span>${escapeHTML(t)}</span>`).join('');
  $('#community-traits-editor').innerHTML=communityTraits.map((t,i)=>`<button type="button" data-trait-index="${i}" title="Удалить особенность">${escapeHTML(t)} ×</button>`).join('');
  $('#community-trait-add').disabled=communityTraits.length>=5;
  document.querySelectorAll('[data-banner-color]').forEach(b=>b.classList.toggle('active',b.dataset.bannerColor.toLowerCase()===$('#community-banner-color').value.toLowerCase()));
}
$('#community-settings-open').addEventListener('click', () => {
  const c = communities.find(x => x.id === selectedCommunityId); if (!c || c.owner_id !== user.id) return;
  settingsCommunityId = c.id; communityIconFile = null; communityRemoveIcon = false; clearCommunityIconPreview(); clearCommunityBannerPreview();
  $('#community-settings-name').value = c.name; $('#community-settings-description').value = c.description || ''; $('#community-settings-icon').value = '';
  $('#community-banner-color').value = validColor(c.banner_color || '#59233c'); communityTraits=Array.isArray(c.traits)?c.traits.slice(0,5):[]; $('#community-trait-input').value=''; showCommunitySettingsTab('profile');
  showCommunitySettingsPreview(c); $('#community-settings-dialog').showModal();
});
$('#community-settings-close').addEventListener('click', () => $('#community-settings-dialog').close());
$('#community-settings-dialog').addEventListener('close', () => { clearCommunityIconPreview(); clearCommunityBannerPreview(); communityIconFile = null; settingsCommunityId = null; });
for (const selector of ['#community-settings-name','#community-settings-description','#community-banner-color']) $(selector).addEventListener('input', () => showCommunitySettingsPreview(communities.find(c => c.id === settingsCommunityId)));
document.querySelectorAll('[data-banner-color]').forEach(button=>button.addEventListener('click',()=>{$('#community-banner-color').value=button.dataset.bannerColor;showCommunitySettingsPreview(communities.find(c=>c.id===settingsCommunityId));}));
$('#community-trait-add').addEventListener('click',()=>{const input=$('#community-trait-input'),value=input.value.trim();if(!value)return;if(communityTraits.length>=5)return notify('Можно добавить не более пяти особенностей.');if(communityTraits.some(t=>t.toLocaleLowerCase()===value.toLocaleLowerCase()))return notify('Такая особенность уже добавлена.');communityTraits.push(value);input.value='';showCommunitySettingsPreview(communities.find(c=>c.id===settingsCommunityId));});
$('#community-trait-input').addEventListener('keydown',e=>{if(e.key==='Enter'){e.preventDefault();$('#community-trait-add').click();}});
$('#community-traits-editor').addEventListener('click',e=>{const button=e.target.closest('[data-trait-index]');if(!button)return;const index=Number(button.dataset.traitIndex);if(Number.isInteger(index)&&index>=0&&index<communityTraits.length){communityTraits.splice(index,1);showCommunitySettingsPreview(communities.find(c=>c.id===settingsCommunityId));}});
function showCommunitySettingsTab(tab){for(const [name,id] of [['profile','#community-settings-form'],['members','#community-settings-members'],['invites','#community-settings-invites'],['delete','#community-settings-delete']])$(id).classList.toggle('hidden',name!==tab);document.querySelectorAll('[data-community-settings-tab]').forEach(b=>{b.classList.toggle('active',b.dataset.communitySettingsTab===tab);b.setAttribute('aria-pressed',String(b.dataset.communitySettingsTab===tab));});$('#community-settings-title').textContent=({profile:'Профиль сообщества',members:'Участники и роли',invites:'Приглашения',delete:'Удаление сообщества'})[tab];}
document.querySelectorAll('[data-community-settings-tab]').forEach(b=>b.addEventListener('click',()=>showCommunitySettingsTab(b.dataset.communitySettingsTab)));
function leaveCommunitySettingsFor(target){if(!settingsCommunityId || selectedCommunityId!==settingsCommunityId)return;if(!window.confirm('Перейти? Несохранённые изменения профиля будут потеряны.'))return;$('#community-settings-dialog').close();$(target).click();}
$('#community-settings-members-open').addEventListener('click',()=>leaveCommunitySettingsFor('#community-members-open'));
$('#community-settings-invite-open').addEventListener('click',()=>leaveCommunitySettingsFor('#community-copy-invite'));
$('#community-invite-revoke').addEventListener('click',async()=>{
 const button=$('#community-invite-revoke'),id=settingsCommunityId,uid=user?.id,epoch=mediaCacheEpoch,community=communities.find(c=>c.id===id);
 if(!id || !uid || !community || community.owner_id!==uid || button.disabled)return;
 if(!window.confirm('Отозвать все действующие ссылки-приглашения? Уже вступившие участники останутся в сообществе.'))return;
 setBusy(button,true);try{const {data,error}=await client.rpc('revoke_community_invites',{p_community_id:id});if(error)throw error;if(user?.id===uid && mediaCacheEpoch===epoch)notify(data?'Ссылки-приглашения отозваны.':'Ссылок-приглашений не найдено.');}catch(error){if(['PGRST202','42883'].includes(error.code))notify('Для отзыва приглашений выполните актуальный setup_all.sql в Supabase.');else fail(error);}finally{setBusy(button,false);}
});

$('#community-banner-file').addEventListener('change',e=>{const file=e.target.files[0];e.target.value='';if(!file)return;if(!validBannerFile(file))return notify('Выберите JPG, PNG, WebP или GIF размером до 5 МБ.');clearCommunityBannerPreview();communityBannerFile=file;communityBannerPreviewUrl=URL.createObjectURL(file);showCommunitySettingsPreview(communities.find(c=>c.id===settingsCommunityId));});
$('#community-banner-remove').addEventListener('click',()=>{clearCommunityBannerPreview();communityBannerRemove=true;showCommunitySettingsPreview(communities.find(c=>c.id===settingsCommunityId));});
$('#community-settings-icon').addEventListener('change', e => {
  const file = e.target.files[0]; if (!file) return;
  if (!['image/jpeg','image/png','image/webp','image/gif'].includes(file.type) || file.size > 3 * 1024 * 1024) { e.target.value = ''; return notify('Выберите JPG, PNG, WebP или GIF размером до 3 МБ.'); }
  clearCommunityIconPreview(); communityIconFile = file; communityRemoveIcon = false; communityIconPreview = URL.createObjectURL(file); showCommunitySettingsPreview();
});
$('#community-settings-remove-icon').addEventListener('click', () => { clearCommunityIconPreview(); communityIconFile = null; communityRemoveIcon = true; $('#community-settings-icon').value = ''; showCommunitySettingsPreview(); });
$('#community-settings-form').addEventListener('submit', async e => {
  e.preventDefault(); const id = settingsCommunityId, c = communities.find(x => x.id === id), button = e.submitter;
  if (!c || c.owner_id !== user.id) return;
  const name = $('#community-settings-name').value.trim(), description = $('#community-settings-description').value.trim(), file = communityIconFile, bannerFile=communityBannerFile, removeBanner=communityBannerRemove, removeIcon=communityRemoveIcon, uid=user.id, bannerColor=$('#community-banner-color').value, traits=communityTraits.slice();
  if (!name) return; setBusy(button, true); let uploaded = null, saved = false;
  try {
    let bannerPath=removeBanner ? null : c.banner_path || null;
    if(bannerFile){const newPath=`${uid}/${crypto.randomUUID()}`;const result=await client.storage.from('profile-banners').upload(newPath,bannerFile,{contentType:bannerFile.type,upsert:false});if(result.error)throw result.error;bannerPath=newPath;}
    if(!user || user.id!==uid)throw new Error('Сеанс изменился. Попробуйте снова.');
    let path = removeIcon ? null : c.avatar_path || null;
    if (file) {
      uploaded = `${user.id}/${crypto.randomUUID()}`;
      const result = await client.storage.from('profile-avatars').upload(uploaded, file, {contentType:file.type,upsert:false});
      if (result.error) { uploaded = null; throw result.error; } path = uploaded;
    }
    const {error} = await client.rpc('update_community_profile_with_banner', {p_community_id:id,p_name:name,p_description:description,p_avatar_path:path,p_banner_color:bannerColor,p_traits:traits,p_banner_path:bannerPath});
    if (error) throw error; saved = true;
    if (settingsCommunityId === id && $('#community-settings-dialog').open) $('#community-settings-dialog').close();
    await loadRooms(); notify('Настройки сообщества сохранены.');
  } catch (error) {
    if (uploaded && !saved) client.storage.from('profile-avatars').remove([uploaded]).catch(console.error);
    if (['PGRST202','42883'].includes(error.code)) notify('Для новых настроек выполните обновлённый setup_all.sql в Supabase.'); else fail(error);
  } finally { setBusy(button, false); }
});
$('#delete-community').addEventListener('click', async () => {
  const id = settingsCommunityId, c = communities.find(x => x.id === id); if (!c || c.owner_id !== user.id) return;
  if (!window.confirm(`Удалить сообщество «${c.name}», все его каналы и сообщения для всех участников? Это нельзя отменить. Файлы в хранилище останутся и потребуют отдельной очистки.`)) return;
  const button = $('#delete-community'); setBusy(button, true);
  try {
    const {error} = await client.rpc('delete_community', {p_community_id:id}); if (error) throw error;
    if (settingsCommunityId === id && $('#community-settings-dialog').open) $('#community-settings-dialog').close();
    if (groupCall?.voice && (c.voice_channels || []).includes(groupCall.roomId)) finishGroupCall(false);
    if (selectedCommunityId === id) selectedCommunityId = null;
    if (activeRoom && c.channels.includes(activeRoom.id)) { activeRoom = null; $('#messages').replaceChildren(); $('#chat').classList.add('hidden'); $('#empty-state').classList.remove('hidden'); $('#app').classList.remove('chat-open'); syncCallDock(); }
    await loadRooms(); notify('Сообщество удалено.');
  } catch (error) { fail(error); } finally { setBusy(button, false); }
});

// Меню использует существующие проверки прав; выход дополнительно проверяется в базе.
$('#community-menu-toggle').addEventListener('click',()=>{if(!selectedCommunityId)return;const open=$('#community-menu').classList.contains('hidden');$('#community-menu').classList.toggle('hidden',!open);$('#community-menu-toggle').setAttribute('aria-expanded',String(open));openCommunityMenuId=open?selectedCommunityId:null;});
document.addEventListener('click',e=>{if(!$('#community-menu').contains(e.target) && !$('#community-menu-toggle').contains(e.target))closeCommunityMenu();});
document.addEventListener('keydown',e=>{if(e.key==='Escape' && !$('#community-menu').classList.contains('hidden')){e.preventDefault();closeCommunityMenu();$('#community-menu-toggle').focus();}});
function populateCommunityCategorySelect(selector,community,roomId){
 const categories=Array.isArray(community.categories)?community.categories:[];
 const select=$(selector);select.innerHTML='<option value="">Без категории</option>'+categories.map(c=>`<option value="${escapeHTML(c.id)}">${escapeHTML(c.name)}</option>`).join('');
 select.value=categories.some(c=>c.id===community.channel_categories?.[roomId])?community.channel_categories[roomId]:'';
}
async function createCommunityCategory(id,button){
 const uid=user?.id,epoch=mediaCacheEpoch,c=communities.find(c=>c.id===id);if(!canManageCommunityChannels(c,uid) || button.disabled)return;
 const name=window.prompt('Название категории (до 80 символов):');if(name===null)return;const trimmed=name.trim();if(!trimmed || trimmed.length>80)return notify('Название категории — от 1 до 80 символов.');
 if(user?.id!==uid || mediaCacheEpoch!==epoch || selectedCommunityId!==id || !communities.some(c=>c.id===id && canManageCommunityChannels(c,uid)))return;
 setBusy(button,true);try{const {error}=await client.rpc('create_community_category',{p_community_id:id,p_name:trimmed});if(error)throw error;if(user?.id!==uid || mediaCacheEpoch!==epoch)return;await loadRooms();if(user?.id===uid && mediaCacheEpoch===epoch)notify('Категория создана.');}catch(error){if(user?.id===uid && mediaCacheEpoch===epoch){if(['PGRST202','42883'].includes(error.code))notify('Для категорий выполните актуальный setup_all.sql.');else fail(error);}}finally{setBusy(button,false);}
}
async function moveCommunityChannel(context,selector,button){
 if(!context || !button || button.disabled || user?.id!==context.userId || context.epoch!==mediaCacheEpoch || selectedCommunityId!==context.communityId)return;
 const c=communities.find(c=>c.id===context.communityId && canManageCommunityChannels(c,context.userId) && [...c.channels,...(c.voice_channels||[])].includes(context.roomId));if(!c)return;
 const category=$(selector).value || null;if(category && !(c.categories||[]).some(x=>x.id===category))return notify('Категория больше недоступна.');
 setBusy(button,true);try{const {error}=await client.rpc('set_community_channel_category',{p_community_id:c.id,p_room_id:context.roomId,p_category_id:category});if(error)throw error;if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch)return;await loadRooms();if(user?.id===context.userId && mediaCacheEpoch===context.epoch)notify('Канал перемещён.');}catch(error){if(user?.id===context.userId && mediaCacheEpoch===context.epoch){if(['PGRST202','42883'].includes(error.code))notify('Для категорий выполните актуальный setup_all.sql.');else fail(error);}}finally{setBusy(button,false);}
}
async function reorderCommunityChannel(context,direction,button){
 if(!context || !button || button.disabled || user?.id!==context.userId || context.epoch!==mediaCacheEpoch || selectedCommunityId!==context.communityId)return;
 const c=communities.find(c=>c.id===context.communityId && canManageCommunityChannels(c,context.userId) && [...c.channels,...(c.voice_channels||[])].includes(context.roomId));if(!c)return;
 setBusy(button,true);try{const {data,error}=await client.rpc('reorder_community_channel',{p_community_id:c.id,p_room_id:context.roomId,p_direction:direction});if(error)throw error;if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch)return;await loadRooms();if(user?.id===context.userId && mediaCacheEpoch===context.epoch)notify(data?'Порядок канала изменён.':'Канал уже на границе списка.');}catch(error){if(user?.id===context.userId && mediaCacheEpoch===context.epoch){if(['PGRST202','42883'].includes(error.code))notify('Для сортировки выполните актуальный setup_all.sql.');else fail(error);}}finally{setBusy(button,false);}
}
for(const [selector,direction,context] of [['#community-text-order-up',-1,()=>channelSettingsContext],['#community-text-order-down',1,()=>channelSettingsContext],['#community-voice-order-up',-1,()=>voiceSettingsContext],['#community-voice-order-down',1,()=>voiceSettingsContext]])$(selector).addEventListener('click',e=>reorderCommunityChannel(context(),direction,e.currentTarget));
$('#community-category-list').addEventListener('click',async e=>{
 const c=communities.find(c=>c.id===selectedCommunityId),uid=user?.id,epoch=mediaCacheEpoch;if(!c || !uid)return;
 const toggle=e.target.closest('[data-category-toggle]');if(toggle){const category=(c.categories||[]).find(x=>x.id===toggle.dataset.categoryToggle);if(!category)return;const key=`${uid}:${c.id}:${category.id}`;if(collapsedCommunityCategories.has(key))collapsedCommunityCategories.delete(key);else collapsedCommunityCategories.add(key);saveCollapsedCommunityCategories(uid);renderRooms();return;}
 const button=e.target.closest('[data-category-edit],[data-category-delete],[data-category-up],[data-category-down]');if(button){const id=button.dataset.categoryEdit || button.dataset.categoryDelete || button.dataset.categoryUp || button.dataset.categoryDown,category=(c.categories||[]).find(x=>x.id===id);if(!category || !canManageCommunityChannels(c,uid) || button.disabled)return;
  let action,args;if(button.dataset.categoryUp || button.dataset.categoryDown){action='reorder_community_category';args={p_community_id:c.id,p_category_id:id,p_direction:button.dataset.categoryUp?-1:1};}else if(button.dataset.categoryEdit){const name=window.prompt('Название категории (до 80 символов):',category.name);if(name===null)return;const trimmed=name.trim();if(!trimmed || trimmed.length>80)return notify('Название категории — от 1 до 80 символов.');action='rename_community_category';args={p_community_id:c.id,p_category_id:id,p_name:trimmed};}
  else{if(!window.confirm(`Удалить категорию «${category.name}»? Каналы и сообщения сохранятся и останутся без категории.`))return;action='delete_community_category';args={p_community_id:c.id,p_category_id:id};}
  if(user?.id!==uid || mediaCacheEpoch!==epoch || selectedCommunityId!==c.id || !communities.some(x=>x.id===c.id && canManageCommunityChannels(x,uid) && (x.categories||[]).some(g=>g.id===id)))return;
  setBusy(button,true);try{const {data,error}=await client.rpc(action,args);if(error)throw error;if(user?.id!==uid || mediaCacheEpoch!==epoch)return;await loadRooms();if(user?.id===uid && mediaCacheEpoch===epoch)notify(action==='reorder_community_category' && data===false?'Категория уже на границе списка.':'Категория обновлена.');}catch(error){if(user?.id===uid && mediaCacheEpoch===epoch)fail(error);}finally{setBusy(button,false);}return;
 }
 const room=e.target.closest('[data-room-id]');if(room)await openRoom(room.dataset.roomId).catch(fail);
});
$('#community-text-category-move').addEventListener('click',e=>moveCommunityChannel(channelSettingsContext,'#community-text-category',e.currentTarget));
$('#community-voice-category-move').addEventListener('click',e=>moveCommunityChannel(voiceSettingsContext,'#community-voice-category',e.currentTarget));
$('#community-menu').addEventListener('click',async e=>{const button=e.target.closest('[data-community-menu-action]');if(!button || button.disabled)return;const action=button.dataset.communityMenuAction,id=selectedCommunityId,c=communities.find(x=>x.id===id);if(!c)return;closeCommunityMenu();const targets={members:'#community-members-open',invite:'#community-copy-invite',settings:'#community-settings-open',channel:'#community-create-channel',voice:'#community-create-voice'};if(targets[action]){if(action==='settings'&&c.owner_id!==user.id)return;if(action==='invite'&&!canManageCommunityInvites(c))return;if(['channel','voice'].includes(action)&&!canManageCommunityChannels(c))return;$(targets[action]).click();return;}if(action==='category'){await createCommunityCategory(id,button);return;}if(action==='revoke-invites'){await revokeCommunityInvites(id,button);return;}if(action==='notifications'){openNotificationScope('community',id);return;}if(action==='read-all'){await markReadScope('community',id,button);return;}if(action!=='leave' || c.owner_id===user.id)return;if(!window.confirm(`Покинуть сообщество «${c.name}»? Вы потеряете доступ к его каналам, но отправленные сообщения сохранятся.`))return;setBusy(button,true);try{const {error}=await client.rpc('leave_community',{p_community_id:id});if(error)throw error;if(groupCall?.voice && (c.voice_channels||[]).includes(groupCall.roomId))finishGroupCall(false);if(activeRoom && [...c.channels,...(c.voice_channels||[])].includes(activeRoom.id)){activeRoom=null;++messageLoadVersion;clearReply();$('#messages').replaceChildren();$('#chat').classList.add('hidden');$('#empty-state').classList.remove('hidden');$('#app').classList.remove('chat-open');syncCallDock();}if(selectedCommunityId===id)selectedCommunityId=null;await loadRooms();notify('Вы покинули сообщество.');}catch(error){if(['PGRST202','42883'].includes(error.code))notify('Для выхода выполните обновлённый setup_all.sql в Supabase.');else fail(error);}finally{setBusy(button,false);}});

// В сообществах доступны общие текстовые каналы.
let communityDialogContext=null;
function openCommunityDialog(mode) {
  if (!communityAvailable) return notify('Сначала выполните обновлённый setup_all.sql в Supabase.');
  if(mode!=='community' && !canManageCommunityChannels(communities.find(c=>c.id===selectedCommunityId)))return notify('Нет права управлять каналами.');
  communityDialogContext={userId:user?.id,epoch:mediaCacheEpoch,communityId:selectedCommunityId};
  communityDialogMode = mode; $('#community-dialog-title').textContent = mode === 'community' ? 'Создать сообщество' : mode === 'voice' ? 'Создать голосовой канал' : 'Создать текстовый канал';
  $('#community-input').value = ''; $('#community-dialog').showModal(); $('#community-input').focus();
}
$('#create-community').addEventListener('click', () => openCommunityDialog('community'));
$('#community-create-channel').addEventListener('click', () => openCommunityDialog('channel'));
$('#community-create-voice').addEventListener('click', () => openCommunityDialog('voice'));
$('#community-close').addEventListener('click', () => $('#community-dialog').close());
$('#community-channel-settings-open').addEventListener('click',async()=>{
 const button=$('#community-channel-settings-open'),room=activeRoom,community=communities.find(c=>c.channels.includes(room?.id)),uid=user?.id,epoch=mediaCacheEpoch;
 if(!room || !canManageCommunityChannels(community,uid) || button.disabled)return;setBusy(button,true);
 try{const topics=await loadCommunityChannelDetails(community.id,true);if(user?.id!==uid || mediaCacheEpoch!==epoch || activeRoom?.id!==room.id || !communities.some(c=>c.id===community.id && canManageCommunityChannels(c,uid) && c.channels.includes(room.id)))return;
  channelSettingsContext={communityId:community.id,roomId:room.id,userId:uid,epoch:mediaCacheEpoch};$('#community-channel-settings-name').value=activeRoom.name || activeRoom.displayName;$('#community-channel-settings-topic').value=topics.get(room.id) || '';$('#community-channel-settings-slowmode').value=String(channelDetailsByCommunity.get(community.id)?.slowmodes?.get(room.id) || 0);populateCommunityCategorySelect('#community-text-category',community,room.id);if(!$('#community-channel-settings-dialog').open)$('#community-channel-settings-dialog').showModal();
 }catch(error){if(['PGRST202','42883'].includes(error.code))notify('Для настроек канала выполните актуальный setup_all.sql в Supabase.');else fail(error);}finally{setBusy(button,false);}
});
$('#community-channel-settings-close').addEventListener('click',()=>$('#community-channel-settings-dialog').close());
$('#community-channel-settings-dialog').addEventListener('close',()=>{channelSettingsContext=null;});
$('#community-channel-settings-form').addEventListener('submit',async e=>{
 e.preventDefault();const context=channelSettingsContext,button=e.submitter;if(!context || !button || button.disabled || user?.id!==context.userId || context.epoch!==mediaCacheEpoch)return;
 const community=communities.find(c=>c.id===context.communityId && canManageCommunityChannels(c,context.userId) && c.channels.includes(context.roomId));if(!community)return notify('Канал больше недоступен.');
 const name=$('#community-channel-settings-name').value.trim(),topic=$('#community-channel-settings-topic').value.trim(),slowmode=Number($('#community-channel-settings-slowmode').value);if(!name || name.length>80 || topic.length>200 || ![0,5,10,15,30,60,120,300,600,900,1800,3600,7200,21600].includes(slowmode))return notify('Проверьте настройки канала.');setBusy(button,true);
 try{const {error}=await client.rpc('update_community_channel_settings',{p_community_id:context.communityId,p_room_id:context.roomId,p_name:name,p_topic:topic,p_slowmode_seconds:slowmode});if(error)throw error;if(user?.id!==context.userId || context.epoch!==mediaCacheEpoch)return;
  const cached=channelDetailsByCommunity.get(context.communityId),topics=new Map(cached?.topics || []),slowmodes=new Map(cached?.slowmodes || []);topics.set(context.roomId,topic);slowmodes.set(context.roomId,slowmode);channelDetailsByCommunity.set(context.communityId,{topics,slowmodes,expires:Date.now()+30000});
  const room=rooms.find(r=>r.id===context.roomId);if(room){room.name=name;room.displayName=name;}if(activeRoom?.id===context.roomId){activeRoom.name=name;activeRoom.displayName=name;updateChatHeader();}if(channelSettingsContext===context && $('#community-channel-settings-dialog').open)$('#community-channel-settings-dialog').close();renderRooms();notify('Канал обновлён.');loadRooms().catch(console.error);
 }catch(error){if(['PGRST202','42883'].includes(error.code))notify('Для настроек канала выполните актуальный setup_all.sql в Supabase.');else fail(error);}finally{setBusy(button,false);}
});
$('#community-channel-list').addEventListener('click', e => { const button = e.target.closest('[data-room-id]'); if (button) openRoom(button.dataset.roomId).catch(fail); });
$('#community-form').addEventListener('submit', async e => {
  e.preventDefault(); const button = e.submitter, name = $('#community-input').value.trim(), mode = communityDialogMode, context=communityDialogContext, id = context?.communityId;
  if (!name || !context || user?.id!==context.userId || mediaCacheEpoch!==context.epoch || (mode!=='community' && (selectedCommunityId!==id || !canManageCommunityChannels(communities.find(c=>c.id===id),context.userId)))) return; setBusy(button, true);
  try {
    const result = mode === 'community' ? await client.rpc('create_community',{p_name:name}) : await client.rpc(mode === 'voice' ? 'create_community_voice' : 'create_community_channel',{p_community_id:id,p_name:name});
    if (result.error) throw result.error;
    if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch || communityDialogContext!==context)return;
    $('#community-dialog').close(); await loadRooms();
    if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch)return;
    if (mode === 'community') { selectedCommunityId = result.data; renderRooms(); }
    else if (selectedCommunityId === id && mode === 'channel') await openRoom(result.data);
    else renderRooms();
  } catch (error) { fail(error); } finally { setBusy(button, false); }
});

// Список участников и простые роли сообщества.
let membersCommunityId = null, communityMembers = [];
async function showCommunityMembers(id) {
  const {data,error} = await client.rpc('list_community_members',{p_community_id:id}); if (error) throw error;
  if (membersCommunityId !== id || !$('#community-members-dialog').open) return;
  communityMembers = data || []; await Promise.all(communityMembers.map(resolveAvatar));
  if (membersCommunityId !== id || !$('#community-members-dialog').open) return;
  const community = communities.find(c => c.id === id); if (!community) return;
  const owner = community.owner_id === user.id, actor = communityMembers.find(m => m.id === user.id);
  $('#community-members-list').innerHTML = communityMembers.map(member => {
    const isOwner = member.id === community.owner_id, isAdmin = member.role === 'admin';
    const role = isOwner ? 'Владелец' : isAdmin ? 'Администратор' : member.can_moderate ? 'Модератор' : 'Участник';
    const roleButton = owner && !isOwner ? `<button type="button" class="member-action" data-community-action="role" data-id="${escapeHTML(member.id)}" data-admin="${isAdmin}">${isAdmin ? 'Снять админа' : 'Сделать админом'}</button>` : '';
    const removeButton = member.id !== user.id && !isOwner && (owner || ((actor?.role === 'admin' || actor?.can_moderate) && !isAdmin && !member.can_moderate)) ? `<button type="button" class="member-action danger" data-community-action="remove" data-id="${escapeHTML(member.id)}">Удалить</button>` : '';
    const banButton = member.id !== user.id && !isOwner && (owner || ((actor?.role === 'admin' || actor?.can_moderate) && !isAdmin && !member.can_moderate)) ? `<button type="button" class="member-action danger" data-community-action="ban" data-id="${escapeHTML(member.id)}">Заблокировать</button>` : '';
    const timeoutButton = removeButton ? `<button type="button" class="member-action" data-community-action="timeout" data-id="${escapeHTML(member.id)}">${member.timeout_until ? 'Изменить ограничение' : 'Ограничить общение'}</button>` : '';
    return `<div class="member-row"><span class="avatar" style="background:${avatarColor(member.avatar_color)}">${avatarContents(member,member.name)}</span><div class="member-info"><strong>${escapeHTML(member.name || 'Участник')}</strong><small>${role}${member.username ? ' · @' + escapeHTML(member.username) : ''}${member.timeout_until ? ' · Ограничен до ' + escapeHTML(new Date(member.timeout_until).toLocaleString()) : ''}</small></div><div class="member-actions">${roleButton}${removeButton}${banButton}${timeoutButton}</div></div>`;
  }).join('');
  await showCustomCommunityRoles(id,owner);
  if (membersCommunityId !== id || !$('#community-members-dialog').open) return;
  const canModerate=owner || actor?.role==='admin' || !!actor?.can_moderate; $('#community-moderation').classList.toggle('hidden',!canModerate); if(canModerate) await showCommunityModeration(id);
}
async function showCustomCommunityRoles(id,owner){
 const {data,error}=await client.rpc('list_community_custom_roles',{p_community_id:id});
 if(membersCommunityId!==id || !$('#community-members-dialog').open)return;
 $('#community-custom-roles-owner').classList.toggle('hidden',!owner || !!error);
 if(error){$('#community-custom-roles-content').textContent='Не удалось загрузить роли. Выполните актуальный setup_all.sql.';return;}
 const roles=Array.isArray(data?.roles)?data.roles:[], assignments=Array.isArray(data?.assignments)?data.assignments:[];
 $('#community-custom-roles-content').innerHTML=roles.map(r=>`<div class="moderation-row"><span><span class="custom-role-chip" style="border-color:${validColor(r.color)};color:${validColor(r.color)}">${escapeHTML(r.name)}</span><small>${r.can_moderate?'Модерация участников включена':'Без права модерации'} · ${r.can_manage_channels?'Управление каналами включено':'Без управления каналами'} · ${r.can_manage_invites?'Управление приглашениями включено':'Без управления приглашениями'} · ${r.can_manage_messages?'Управление сообщениями включено':'Без управления сообщениями'}</small></span>${owner ? `<div class="member-actions"><button type="button" class="member-action" data-edit-custom-role="${escapeHTML(r.id)}" data-role-name="${escapeHTML(r.name)}" data-role-color="${validColor(r.color)}">Изменить</button><button type="button" class="member-action" data-role-permission="${escapeHTML(r.id)}" data-enabled="${!!r.can_moderate}">${r.can_moderate?'Отключить модерацию':'Разрешить модерацию'}</button><button type="button" class="member-action" data-channel-permission="${escapeHTML(r.id)}" data-enabled="${!!r.can_manage_channels}">${r.can_manage_channels?'Отключить управление каналами':'Разрешить управление каналами'}</button><button type="button" class="member-action" data-invite-permission="${escapeHTML(r.id)}" data-enabled="${!!r.can_manage_invites}">${r.can_manage_invites?'Отключить управление приглашениями':'Разрешить управление приглашениями'}</button><button type="button" class="member-action" data-message-permission="${escapeHTML(r.id)}" data-enabled="${!!r.can_manage_messages}">${r.can_manage_messages?'Отключить управление сообщениями':'Разрешить управление сообщениями'}</button><button type="button" class="member-action danger" data-delete-custom-role="${escapeHTML(r.id)}">Удалить роль</button></div>` : ''}</div>`).join('') || '<p class="modal-hint">Пользовательских ролей пока нет.</p>';
 const memberSelect=$('#community-role-member'),roleSelect=$('#community-role-select'),prevMember=memberSelect.value,prevRole=roleSelect.value;
 memberSelect.innerHTML=communityMembers.map(m=>`<option value="${escapeHTML(m.id)}">${escapeHTML(m.name || 'Участник')}</option>`).join('');
 roleSelect.innerHTML=roles.map(r=>`<option value="${escapeHTML(r.id)}">${escapeHTML(r.name)}</option>`).join('');
 if([...memberSelect.options].some(x=>x.value===prevMember))memberSelect.value=prevMember;if([...roleSelect.options].some(x=>x.value===prevRole))roleSelect.value=prevRole;
 // Отображаем назначения отдельно: метки видны всем участникам, действия — только владельцу.
 const byId=new Map(roles.map(r=>[r.id,r]));
 for(const a of assignments){const role=byId.get(a.role_id),member=communityMembers.find(m=>m.id===a.user_id);if(!role || !member)continue;const row=document.createElement('div');row.className='custom-role-assignment';const label=document.createElement('span');label.textContent=`${member.name || 'Участник'} — ${role.name}`;label.style.color=validColor(role.color);row.append(label);if(owner){const btn=document.createElement('button');btn.type='button';btn.className='member-action';btn.dataset.unassignRole=role.id;btn.dataset.userId=member.id;btn.textContent='Снять';row.append(btn);}$('#community-custom-roles-content').append(row);}
}
async function updateCustomRole(id,button,action,args){const uid=user?.id,epoch=mediaCacheEpoch;if(!id || !uid || button.disabled || !communities.some(c=>c.id===id && c.owner_id===uid))return;setBusy(button,true);try{const {error}=await client.rpc(action,args);if(error)throw error;if(user?.id!==uid || mediaCacheEpoch!==epoch)return;if(['set_custom_role_channel_management','set_custom_role_invite_management','set_custom_role_message_management','set_custom_role_moderation','set_community_custom_role','delete_community_custom_role'].includes(action))await loadRooms();if(user?.id!==uid || mediaCacheEpoch!==epoch)return;if(membersCommunityId===id)await showCommunityMembers(id);notify('Роли обновлены.');return true;}catch(error){if(error.code==='23505')notify('Роль с таким названием уже существует.');else if(['PGRST202','42883'].includes(error.code))notify('Обновите базу: выполните актуальный setup_all.sql.');else fail(error);}finally{setBusy(button,false);}}
$('#community-role-create').addEventListener('submit',async e=>{e.preventDefault();const id=membersCommunityId,button=e.currentTarget.querySelector('button');if(!id)return;const name=$('#community-role-name').value.trim();if(!name)return;if(await updateCustomRole(id,button,'create_community_custom_role',{p_community_id:id,p_name:name,p_color:$('#community-role-color').value}) && membersCommunityId===id)$('#community-role-name').value='';});
$('#community-role-assign').addEventListener('submit',async e=>{e.preventDefault();const id=membersCommunityId,button=e.currentTarget.querySelector('button'),role=$('#community-role-select').value,member=$('#community-role-member').value;if(!id||!role||!member)return;await updateCustomRole(id,button,'set_community_custom_role',{p_community_id:id,p_role_id:role,p_user_id:member,p_assigned:true});});
$('#community-custom-roles-content').addEventListener('click',async e=>{const button=e.target.closest('[data-delete-custom-role],[data-unassign-role],[data-role-permission],[data-edit-custom-role],[data-channel-permission],[data-invite-permission],[data-message-permission]'),id=membersCommunityId;if(!button || !id)return;if(button.dataset.messagePermission){const enable=button.dataset.enabled!=='true';if(!confirm(enable?'Разрешить всем участникам с этой ролью удалять любые сообщения для всех и управлять закреплениями в текстовых каналах? Удаление сообщений необратимо.':'Отключить право управления сообщениями у этой роли?'))return;await updateCustomRole(id,button,'set_custom_role_message_management',{p_community_id:id,p_role_id:button.dataset.messagePermission,p_enabled:enable});}else if(button.dataset.invitePermission){const enable=button.dataset.enabled!=='true';if(!confirm(enable?'Разрешить всем участникам с этой ролью создавать и отзывать ссылки-приглашения? Новая ссылка отменяет предыдущую.':'Отключить право управления приглашениями у этой роли?'))return;await updateCustomRole(id,button,'set_custom_role_invite_management',{p_community_id:id,p_role_id:button.dataset.invitePermission,p_enabled:enable});}else if(button.dataset.channelPermission){const enable=button.dataset.enabled!=='true';if(!confirm(enable?'Разрешить всем участникам с этой ролью создавать, изменять и удалять текстовые и голосовые каналы? Удаление текстового канала удалит его сообщения для всех.':'Отключить право управления каналами у этой роли?'))return;await updateCustomRole(id,button,'set_custom_role_channel_management',{p_community_id:id,p_role_id:button.dataset.channelPermission,p_enabled:enable});}else if(button.dataset.editCustomRole){const name=prompt('Название роли (до 32 символов):',button.dataset.roleName);if(name===null)return;const trimmed=name.trim();if(!trimmed || trimmed.length>32)return notify('Название роли — от 1 до 32 символов.');const color=prompt('Цвет роли в формате #RRGGBB:',button.dataset.roleColor);if(color===null)return;if(!/^#[0-9a-f]{6}$/i.test(color.trim()))return notify('Введите цвет в формате #RRGGBB.');await updateCustomRole(id,button,'update_community_custom_role',{p_community_id:id,p_role_id:button.dataset.editCustomRole,p_name:trimmed,p_color:color.trim()});}else if(button.dataset.rolePermission){const enable=button.dataset.enabled!=='true';if(!confirm(enable?'Разрешить всем участникам с этой ролью удалять и блокировать обычных участников, разблокировать пользователей и просматривать журнал?':'Отключить право модерации для всех участников с этой ролью?'))return;await updateCustomRole(id,button,'set_custom_role_moderation',{p_community_id:id,p_role_id:button.dataset.rolePermission,p_enabled:enable});}else if(button.dataset.deleteCustomRole){if(!confirm('Удалить роль у всех участников?'))return;await updateCustomRole(id,button,'delete_community_custom_role',{p_community_id:id,p_role_id:button.dataset.deleteCustomRole});}else if(button.dataset.unassignRole)await updateCustomRole(id,button,'set_community_custom_role',{p_community_id:id,p_role_id:button.dataset.unassignRole,p_user_id:button.dataset.userId,p_assigned:false});});
async function showCommunityModeration(id){
 const {data,error}=await client.rpc('list_community_moderation',{p_community_id:id}); if(membersCommunityId!==id || !$('#community-members-dialog').open)return; if(error){$('#community-ban-list').textContent='Не удалось загрузить блокировки. Выполните актуальный setup_all.sql.';$('#community-moderation-log').textContent='';return;}
 $('#community-ban-list').innerHTML=(data.bans||[]).map(b=>`<div class="moderation-row"><span><strong>${escapeHTML(b.name || 'Участник')}</strong>${b.reason ? `<small>${escapeHTML(b.reason)}</small>` : ''}</span><button type="button" class="member-action" data-unban-id="${escapeHTML(b.id)}">Разблокировать</button></div>`).join('') || '<p class="modal-hint">Нет блокировок.</p>';
 const actionLabels={ban:'заблокировал',unban:'разблокировал',member_join:'добавил участника / участник вступил',member_leave:'участник вышел или был удалён',admin_grant:'назначил администратора',admin_revoke:'снял администратора',role_create:'создал роль',role_delete:'удалил роль',role_edit:'изменил название или цвет роли',role_permissions:'изменил права роли',role_assign:'назначил роль участнику',role_unassign:'снял роль участника',category_create:'создал категорию',category_edit:'изменил категорию',category_delete:'удалил категорию',category_move:'переместил канал',pin_add:'закрепил сообщение',pin_remove:'открепил сообщение',message_delete:'удалил сообщение участника',timeout_set:'ограничил общение участника',timeout_remove:'снял ограничение общения участника',text_create:'создал текстовый канал',text_delete:'удалил текстовый канал',text_edit:'изменил текстовый канал',voice_create:'создал голосовой канал',voice_delete:'удалил голосовой канал',voice_edit:'изменил голосовой канал',invite_create:'создал ссылку-приглашение',invite_revoke:'отозвал приглашения',settings_update:'изменил настройки сообщества'};
 const targetActions=new Set(['ban','unban','member_join','member_leave','admin_grant','admin_revoke','role_assign','role_unassign','message_delete','timeout_set','timeout_remove']);
 $('#community-moderation-log').innerHTML=(data.log||[]).map(l=>`<div class="moderation-entry"><strong>${escapeHTML(l.actor)}</strong> ${escapeHTML(actionLabels[l.action] || 'выполнил действие')}${targetActions.has(l.action)?` <strong>${escapeHTML(l.target)}</strong>`:''}<small>${escapeHTML(new Date(l.created_at).toLocaleString())}${l.reason ? ' · '+escapeHTML(l.reason):''}</small></div>`).join('') || '<p class="modal-hint">Пока нет действий.</p>';
}
$('#community-moderation-refresh').addEventListener('click',()=>{if(membersCommunityId)showCommunityModeration(membersCommunityId).catch(fail);});
$('#community-ban-list').addEventListener('click',async e=>{const button=e.target.closest('[data-unban-id]'),id=membersCommunityId;if(!button||!id||button.disabled)return;if(!confirm('Разблокировать пользователя? Повторное вступление возможно по приглашению.'))return;setBusy(button,true);try{const {error}=await client.rpc('moderate_community_ban',{p_community_id:id,p_user_id:button.dataset.unbanId,p_ban:false,p_reason:''});if(error)throw error;await showCommunityModeration(id);notify('Пользователь разблокирован.');}catch(error){fail(error);}finally{setBusy(button,false);}});
$('#community-members-open').addEventListener('click', () => {
  if (!selectedCommunityId) return; membersCommunityId = selectedCommunityId;
  $('#community-members-list').textContent = 'Загрузка...'; $('#community-custom-roles-content').textContent='Загрузка...'; $('#community-custom-roles-owner').classList.add('hidden'); $('#community-role-create').reset(); $('#community-moderation').classList.add('hidden'); $('#community-members-dialog').showModal(); showCommunityMembers(membersCommunityId).catch(fail);
});
$('#community-members-close').addEventListener('click', () => $('#community-members-dialog').close());
$('#community-members-dialog').addEventListener('close', () => { if($('#community-timeout-dialog').open)$('#community-timeout-dialog').close(); membersCommunityId = null; communityMembers = []; });
$('#community-members-list').addEventListener('click', async e => {
  const button = e.target.closest('[data-community-action]'), id = membersCommunityId; if (!button || !id) return;
  const member = communityMembers.find(m => m.id === button.dataset.id); if (!member) return;
  const remove = button.dataset.communityAction === 'remove', ban=button.dataset.communityAction === 'ban';
  if(button.dataset.communityAction === 'timeout') {
    timeoutContext={communityId:id,memberId:member.id,userId:user?.id,epoch:mediaCacheEpoch};
    $('#community-timeout-member').textContent=`Участник: ${member.name || 'Участник'}${member.timeout_until ? ' · ограничение до '+new Date(member.timeout_until).toLocaleString() : ''}`;
    $('#community-timeout-duration').value=member.timeout_until ? '0' : '600';$('#community-timeout-reason').value='';
    if(!$('#community-timeout-dialog').open)$('#community-timeout-dialog').showModal();return;
  }

  let reason=''; if(ban){reason=window.prompt(`Причина блокировки ${member.name || 'участника'} (необязательно, до 200 символов):`,'');if(reason===null)return;reason=reason.trim();if(reason.length>200)return notify('Причина — не более 200 символов.');if(!window.confirm('Заблокировать участника и удалить его из всех каналов сообщества? Сообщения сохранятся.'))return;}
  if (remove && !window.confirm(`Удалить ${member.name || 'участника'} из сообщества и всех его каналов?`)) return;
  setBusy(button,true);
  try {
    const result = ban ? await client.rpc('moderate_community_ban',{p_community_id:id,p_user_id:member.id,p_ban:true,p_reason:reason}) : remove ? await client.rpc('remove_community_member',{p_community_id:id,p_user_id:member.id}) : await client.rpc('set_community_admin',{p_community_id:id,p_user_id:member.id,p_admin:button.dataset.admin !== 'true'});
    if (result.error) throw result.error;
    if (membersCommunityId === id) await showCommunityMembers(id);
    await loadRooms(); notify(ban ? 'Участник заблокирован.' : remove ? 'Участник удалён.' : 'Роль изменена.');
  } catch (error) { fail(error); } finally { setBusy(button,false); }
});

let timeoutContext=null;
$('#community-timeout-close').addEventListener('click',()=>$('#community-timeout-dialog').close());
$('#community-timeout-dialog').addEventListener('close',()=>{timeoutContext=null;$('#community-timeout-reason').value='';});
$('#community-timeout-form').addEventListener('submit',async e=>{
 e.preventDefault();const context=timeoutContext,button=e.submitter;if(!context || !button || button.disabled || user?.id!==context.userId || mediaCacheEpoch!==context.epoch || membersCommunityId!==context.communityId || !$('#community-members-dialog').open)return;
 const duration=Number($('#community-timeout-duration').value),reason=$('#community-timeout-reason').value.trim();if(![0,60,300,600,3600,86400,604800,2419200].includes(duration) || reason.length>200)return notify('Проверьте срок и причину.');
 setBusy(button,true);try{
  const {error}=await client.rpc('set_community_timeout',{p_community_id:context.communityId,p_user_id:context.memberId,p_duration_seconds:duration,p_reason:reason});if(error)throw error;
  if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch)return;
  if(timeoutContext===context && $('#community-timeout-dialog').open)$('#community-timeout-dialog').close();
  if(membersCommunityId===context.communityId && $('#community-members-dialog').open)await showCommunityMembers(context.communityId);
  notify(duration ? 'Общение участника ограничено.' : 'Ограничение снято.');
 }catch(error){if(user?.id!==context.userId || mediaCacheEpoch!==context.epoch)return;if(['PGRST202','42883'].includes(error.code))notify('Обновите базу: выполните актуальный setup_all.sql.');else fail(error);}finally{setBusy(button,false);}
});

// Список участников голосовых каналов обновляется вместе с комнатами, без подключения к ним.
async function refreshVisibleVoiceRoster() {
  const id = selectedCommunityId, c = communities.find(x => x.id === id); if (!c || voiceRosterLoading) return;
  voiceRosterLoading = true;
  try {
    const values = await Promise.all((c.voice_channels || []).map(async roomId => {
      const {data,error} = await client.rpc('voice_channel_roster',{p_room_id:roomId}); return {roomId,data,error};
    }));
    if (selectedCommunityId !== id) return;
    for (const value of values) if (!value.error) voiceRosterCache.set(value.roomId,value.data || []);
    renderRooms();
  } finally { voiceRosterLoading = false; }
}

// Ссылки создаются владельцем и действуют семь дней; новая ссылка отзывает старую.
async function acceptCommunityInvite() {
  const token = pendingCommunityInvite; if (!token || !user) return;
  if (!window.confirm('Принять приглашение и вступить в сообщество?')) { pendingCommunityInvite = null; try { sessionStorage.removeItem('pendingCommunityInvite'); } catch (_) {} return; }
  try {
    const {data, error} = await client.rpc('join_community_invite',{p_token:token}); if (error) throw error;
    pendingCommunityInvite = null; try { sessionStorage.removeItem('pendingCommunityInvite'); } catch (_) {}
    await loadRooms(); selectedCommunityId = data; renderRooms();
    const community = communities.find(c => c.id === data), first = community?.channels.find(id => rooms.some(r => r.id === id));
    if (first) await openRoom(first); notify('Вы вступили в сообщество.');
  } catch (error) {
    if (error.code === 'P0001' || error.code === '22P02') { pendingCommunityInvite = null; try { sessionStorage.removeItem('pendingCommunityInvite'); } catch (_) {} }
    fail(error);
  }
}
async function revokeCommunityInvites(id,button){
 const uid=user?.id,epoch=mediaCacheEpoch,c=communities.find(c=>c.id===id);
 if(!canManageCommunityInvites(c,uid) || button.disabled)return;
 if(!window.confirm('Отозвать все действующие ссылки-приглашения? Уже вступившие участники останутся в сообществе.'))return;
 if(user?.id!==uid || mediaCacheEpoch!==epoch || selectedCommunityId!==id || !communities.some(c=>c.id===id && canManageCommunityInvites(c,uid)))return;
 setBusy(button,true);try{const {data,error}=await client.rpc('revoke_community_invites',{p_community_id:id});if(error)throw error;if(user?.id===uid && mediaCacheEpoch===epoch)notify(data?'Ссылки-приглашения отозваны.':'Ссылок-приглашений не найдено.');}catch(error){if(user?.id===uid && mediaCacheEpoch===epoch)fail(error);}finally{setBusy(button,false);}
}
let inviteOptionsContext=null;
$('#community-copy-invite').addEventListener('click', () => {
 const c=communities.find(c=>c.id===selectedCommunityId),uid=user?.id,button=$('#community-copy-invite');
 if(!canManageCommunityInvites(c,uid) || button.disabled)return;
 inviteOptionsContext={id:c.id,uid,epoch:mediaCacheEpoch};
 $('#community-invite-duration').value='604800';$('#community-invite-max-uses').value='0';
 if(!$('#community-invite-options-dialog').open)$('#community-invite-options-dialog').showModal();
});
$('#community-invite-options-close').addEventListener('click',()=>$('#community-invite-options-dialog').close());
$('#community-invite-options-form').addEventListener('submit',async e=>{
 e.preventDefault();const context=inviteOptionsContext,button=e.submitter;
 if(!context || !button || button.disabled || user?.id!==context.uid || mediaCacheEpoch!==context.epoch || selectedCommunityId!==context.id || !communities.some(c=>c.id===context.id && canManageCommunityInvites(c,context.uid)))return;
 const duration=Number($('#community-invite-duration').value),maxUses=Number($('#community-invite-max-uses').value);
 if(![1800,3600,21600,43200,86400,604800].includes(duration) || ![0,1,5,10,25,50,100].includes(maxUses))return notify('Проверьте параметры приглашения.');
 if(!window.confirm('Создать ссылку? Предыдущая ссылка перестанет действовать.'))return;
 if(user?.id!==context.uid || mediaCacheEpoch!==context.epoch || selectedCommunityId!==context.id || inviteOptionsContext!==context || !communities.some(c=>c.id===context.id && canManageCommunityInvites(c,context.uid)))return;
 setBusy(button,true);
 try{
  const {data,error}=await client.rpc('create_community_invite_with_options',{p_community_id:context.id,p_duration_seconds:duration,p_max_uses:maxUses});if(error)throw error;
  if(user?.id!==context.uid || mediaCacheEpoch!==context.epoch || selectedCommunityId!==context.id || inviteOptionsContext!==context || !communities.some(c=>c.id===context.id && canManageCommunityInvites(c,context.uid)))return;
  $('#community-invite-options-dialog').close();const url=new URL(location.href);url.hash=new URLSearchParams({invite:data}).toString();
  $('#community-invite-link').value=url.toString();if(!$('#community-invite-link-dialog').open)$('#community-invite-link-dialog').showModal();
 }catch(error){if(user?.id===context.uid && mediaCacheEpoch===context.epoch){if(['PGRST202','42883'].includes(error.code))notify('Для настроек приглашений выполните актуальный setup_all.sql в Supabase.');else fail(error);}}finally{setBusy(button,false);}
});
$('#community-invite-link-close').addEventListener('click', () => $('#community-invite-link-dialog').close());
$('#community-invite-link-copy').addEventListener('click', async () => {
  const input = $('#community-invite-link');
  try { await navigator.clipboard.writeText(input.value); notify('Ссылка скопирована.'); }
  catch (_) { input.focus(); input.select(); notify('Выделите и скопируйте ссылку вручную.'); }
});

// Голосовая комната использует те же WebRTC-пиры, но без звонков и рингтона.
function mergeVoiceRoster(g, roster) {
  g.voiceRoster = roster;
  for (const member of roster) {
    const known = g.members.find(m => m.id === member.id);
    if (known) { known.name = member.name || known.name; known.profile = member.profile || known.profile; }
    else g.members.push(member);
  }
}
async function refreshVoiceSession(g) {
  if (groupCall !== g || !g.voiceSession || g.refreshingVoice) return;
  g.refreshingVoice = true;
  try {
    const {data,error} = await client.rpc('heartbeat_voice_channel',{p_room_id:g.roomId,p_session_id:g.voiceSession});
    if (error) {
      if (error.code === 'P0001') { notify('Соединение с голосовым каналом потеряно. Войдите снова.'); if (groupCall === g) finishGroupCall(false); }
      else console.error(error);
      return;
    }
    if (groupCall !== g) return;
    mergeVoiceRoster(g,data || []);
    const now = new Set(g.voiceRoster.map(m => m.id));
    for (const id of g.peers.keys()) if (!now.has(id)) removeGroupPeer(g,id);
    // Повторяем приветствие, если сигнал потерялся при подключении к Realtime.
    for (const member of g.voiceRoster) if (member.id !== g.localId && !g.peers.has(member.id)) sendGroupSignal(g,member.id,'group_join').catch(console.error);
  } catch (error) { console.error(error); } finally { g.refreshingVoice = false; }
}
async function joinVoiceChannel(roomId) {
  if (call || groupCall) return notify('Сначала завершите текущий звонок.');
  const community = communities.find(c => (c.voice_channels || []).includes(roomId)), room = rooms.find(r => r.id === roomId);
  if (!community || !room) return notify('Голосовой канал недоступен. Обновите список.');
  const g = createGroupState(room,room.id,false,user.id,false); g.voice = true; g.voiceRoster = []; groupCall = g;
  showGroupCall(g,false); $('#group-call-status').textContent = 'Подключение к голосовому каналу...';
  try {
    if (!await prepareGroupMedia(g)) return;
    const session = crypto.randomUUID();
    const {data,error} = await client.rpc('join_voice_channel',{p_room_id:roomId,p_session_id:session});
    if (error) throw error;
    if (groupCall !== g) { await client.rpc('leave_voice_channel',{p_room_id:roomId,p_session_id:session}); return; }
    g.voiceSession = session; mergeVoiceRoster(g,data || []); g.voiceHeartbeat = setInterval(() => refreshVoiceSession(g),15000);
    voiceRosterCache.set(roomId,g.voiceRoster); renderRooms(); syncSidebarCall();
    await Promise.all(g.voiceRoster.filter(m => m.id !== g.localId).map(m => sendGroupSignal(g,m.id,'group_join').catch(console.error)));
  } catch (error) { if (groupCall === g) { fail(error); finishGroupCall(false); } }
}
async function handleCommunityVoiceClick(e) {
  const settings=e.target.closest('[data-voice-settings]');
  if(settings){
    const id=settings.dataset.voiceSettings,community=communities.find(c=>c.id===selectedCommunityId && (c.voice_channels || []).includes(id)),room=rooms.find(r=>r.id===id),uid=user?.id,epoch=mediaCacheEpoch;
    if(!room || !canManageCommunityChannels(community,uid) || settings.disabled)return;setBusy(settings,true);
    try{const limits=await loadCommunityVoiceDetails(community.id,true);if(user?.id!==uid || mediaCacheEpoch!==epoch || selectedCommunityId!==community.id || !communities.some(c=>c.id===community.id && canManageCommunityChannels(c,uid) && (c.voice_channels || []).includes(id)))return;if(!limits.has(id))return notify('Голосовой канал больше недоступен.');
      voiceSettingsContext={communityId:community.id,roomId:id,userId:uid,epoch};$('#community-voice-settings-name').value=rooms.find(r=>r.id===id)?.name || room.displayName;$('#community-voice-settings-limit').value=String(limits.get(id));populateCommunityCategorySelect('#community-voice-category',community,id);if(!$('#community-voice-settings-dialog').open)$('#community-voice-settings-dialog').showModal();
    }catch(error){if(['PGRST202','42883'].includes(error.code))notify('Для настроек голосового канала выполните актуальный setup_all.sql в Supabase.');else fail(error);}finally{setBusy(settings,false);}return;
  }
  const remove = e.target.closest('[data-delete-voice]');
  if (remove) {
    const room = rooms.find(r => r.id === remove.dataset.deleteVoice),uid=user?.id,epoch=mediaCacheEpoch,community=communities.find(c=>c.id===selectedCommunityId && (c.voice_channels||[]).includes(room?.id)); if (!room || !canManageCommunityChannels(community,uid)) return;
    if (!window.confirm(`Удалить голосовой канал «${room.displayName}» для всех?`)) return;
    if(user?.id!==uid || mediaCacheEpoch!==epoch || selectedCommunityId!==community.id || !communities.some(c=>c.id===community.id && canManageCommunityChannels(c,uid) && (c.voice_channels||[]).includes(room.id)))return;
    setBusy(remove,true);
    try {
      const {error} = await client.rpc('delete_community_voice',{p_room_id:room.id}); if (error) throw error;
      if(user?.id!==uid || mediaCacheEpoch!==epoch)return;
      if (groupCall?.voice && groupCall.roomId === room.id) finishGroupCall(false);
      await loadRooms(); notify('Голосовой канал удалён.');
    } catch (error) { fail(error); } finally { setBusy(remove,false); }
    return;
  }
  const join = e.target.closest('[data-voice-id]'); if (join) await joinVoiceChannel(join.dataset.voiceId);
}
$('#community-voice-list').addEventListener('click',handleCommunityVoiceClick);
$('#community-category-list').addEventListener('click',handleCommunityVoiceClick);

$('#community-voice-settings-close').addEventListener('click',()=>$('#community-voice-settings-dialog').close());
$('#community-voice-settings-dialog').addEventListener('close',()=>{voiceSettingsContext=null;});
$('#community-voice-settings-form').addEventListener('submit',async e=>{
 e.preventDefault();const context=voiceSettingsContext,button=e.submitter;if(!context || !button || button.disabled || user?.id!==context.userId || context.epoch!==mediaCacheEpoch)return;
 const community=communities.find(c=>c.id===context.communityId && canManageCommunityChannels(c,context.userId) && (c.voice_channels || []).includes(context.roomId));if(!community)return notify('Голосовой канал больше недоступен.');
 const name=$('#community-voice-settings-name').value.trim(),limit=Number($('#community-voice-settings-limit').value);if(!name || name.length>80 || !Number.isInteger(limit) || limit<1 || limit>4)return notify('Проверьте название и лимит канала.');setBusy(button,true);
 try{const {error}=await client.rpc('update_community_voice_settings',{p_community_id:context.communityId,p_room_id:context.roomId,p_name:name,p_user_limit:limit});if(error)throw error;if(user?.id!==context.userId || context.epoch!==mediaCacheEpoch)return;
  const cached=voiceDetailsByCommunity.get(context.communityId),limits=new Map(cached?.limits || []);limits.set(context.roomId,limit);voiceDetailsByCommunity.set(context.communityId,{limits,expires:Date.now()+30000});
  const room=rooms.find(r=>r.id===context.roomId);if(room){room.name=name;room.displayName=name;}if(groupCall?.voice && groupCall.roomId===context.roomId){groupCall.roomName=name;$('#group-call-name').textContent=name;syncSidebarCall();}if(voiceSettingsContext===context && $('#community-voice-settings-dialog').open)$('#community-voice-settings-dialog').close();renderRooms();notify('Голосовой канал обновлён.');loadRooms().catch(console.error);
 }catch(error){if(['PGRST202','42883'].includes(error.code))notify('Для настроек голосового канала выполните актуальный setup_all.sql в Supabase.');else fail(error);}finally{setBusy(button,false);}
});

// Файлы находятся в приватном бакете: временные ссылки получают только участники комнаты.
function renderAttachment(message, url) {
  if (!url) return '<div class="attachment">Файл недоступен</div>';
  const safeUrl = escapeHTML(url), name = escapeHTML(message.file_name || 'Файл');
  let preview = '';
  if (/^image\/(jpeg|png|gif|webp|avif)$/i.test(message.file_type)) return `<div class="attachment attachment-image"><a href="${safeUrl}" target="_blank" rel="noopener noreferrer" aria-label="Открыть изображение">${typeof appPreferences!=='undefined' && !appPreferences.showImagePreviews ? 'Открыть изображение' : `<img src="${safeUrl}" alt="Изображение" loading="lazy" decoding="async">`}</a></div>`;
  else if (/^video\/(mp4|webm|ogg)$/i.test(message.file_type)) preview = `<video src="${safeUrl}" controls preload="metadata"></video>`;
  return `<div class="attachment">${preview}<a href="${safeUrl}" target="_blank" rel="noopener noreferrer">📎 ${name}</a></div>`;
}
const composerEmojis = ['😀','😃','😄','😁','😆','😅','😂','🤣','😊','😍','🥰','😘','😎','🤔','😏','😢','😭','😮','😱','😡','🥳','🤗','🤝','👍','👎','👏','🙌','🙏','💪','❤️','🩷','💔','🔥','✨','🎉','🎂','🎁','💯','✅','👀','🚀','🐱','🐶','🌸','☀️','🌙','🍕','☕'];
const emojiPicker = $('#emoji-picker');
emojiPicker.innerHTML = composerEmojis.map(emoji => `<button type="button" data-composer-emoji="${emoji}" aria-label="Вставить ${emoji}">${emoji}</button>`).join('');
$('#emoji-button').addEventListener('click', () => { const opening = emojiPicker.classList.contains('hidden'); emojiPicker.classList.toggle('hidden', !opening); $('#emoji-button').setAttribute('aria-expanded', String(opening)); });
emojiPicker.addEventListener('click', e => { const button = e.target.closest('[data-composer-emoji]'); if (!button) return; const input = $('#message-input'), start = input.selectionStart ?? input.value.length, end = input.selectionEnd ?? start, emoji = button.dataset.composerEmoji; if (input.value.length - (end - start) + emoji.length > input.maxLength) return; input.setRangeText(emoji,start,end,'end'); input.dispatchEvent(new Event('input',{bubbles:true})); input.focus(); });
document.addEventListener('click', e => { if (!emojiPicker.contains(e.target) && !$('#emoji-button').contains(e.target)) { emojiPicker.classList.add('hidden'); $('#emoji-button').setAttribute('aria-expanded','false'); } });
$('#attach-button').addEventListener('click', () => $('#file-input').click());
$('#file-input').addEventListener('change', async e => {
  const file = e.target.files[0], room = activeRoom; e.target.value = '';
  if (!file || !room) return;
  if (file.size > 25 * 1024 * 1024) return notify('Максимальный размер файла — 25 МБ.');
  const path = `${room.id}/${user.id}/${crypto.randomUUID()}`;
  const button = $('#attach-button'); setBusy(button, true); notify('Загрузка файла...');
  let uploaded = false;
  try {
    const {error: uploadError} = await client.storage.from('chat-files').upload(path, file, {contentType:file.type || 'application/octet-stream'});
    if (uploadError) throw uploadError; uploaded = true;
    const {error} = await client.from('messages').insert({room_id:room.id,sender_id:user.id,content:'📎 Файл',file_path:path,file_name:file.name.slice(0,255),file_type:(file.type || 'application/octet-stream').slice(0,100)});
    if (error) throw error;
    await Promise.all([loadMessages(room.id),loadRooms()]);
    if (activeRoom?.id === room.id) $('#messages').scrollTop = $('#messages').scrollHeight;
  } catch (error) { if (uploaded) await client.storage.from('chat-files').remove([path]); fail(error); }
  finally { setBusy(button, false); }
});

// STUN используется как запасной вариант, если функция TURN ещё не настроена.
const ICE_SERVERS = [{urls:'stun:stun.l.google.com:19302'}];
async function getIceServers() {
  try {
    const {data, error} = await client.functions.invoke('turn-credentials', {body:{}});
    if (error || !Array.isArray(data?.iceServers) || !data.iceServers.length) throw error || new Error('Некорректный ответ TURN');
    return data.iceServers;
  } catch (error) {
    console.warn('TURN недоступен:', error);
    notify('TURN не настроен или недоступен. Попробуем прямое соединение.');
    return ICE_SERVERS;
  }
}
// Рингтоны синтезируются локально, без загрузки файлов и передачи в микрофон.
let soundContext = null, ringTimer = null, ringMode = null, ringGeneration = 0;
const ringNodes = new Set();
function ensureSoundContext() {
  if (soundContext) return soundContext;
  const AudioContextClass = window.AudioContext || window.webkitAudioContext;
  if (!AudioContextClass) return null;
  try { soundContext = new AudioContextClass(); return soundContext; }
  catch (error) { console.warn('Звук звонка недоступен:', error); return null; }
}
function unlockCallSound() {
  const context = ensureSoundContext();
  const generation = ringGeneration;
  if (context && context.state === 'suspended') context.resume().then(() => { if (ringMode && generation === ringGeneration) playRingPattern(ringMode); }).catch(() => {});
}
// Браузеры часто разрешают звук только после действия пользователя на странице.
document.addEventListener('pointerdown', unlockCallSound, {passive:true});
document.addEventListener('keydown', unlockCallSound);
function playRingPattern(mode) {
  const context = soundContext;
  if (!context || context.state !== 'running' || ringMode !== mode) return;
  const notes = mode === 'incoming' ? [[523.25, 0, .18], [659.25, .22, .24], [523.25, .55, .18], [659.25, .77, .24]] : [[440, 0, .40]];
  for (const [frequency, delay, duration] of notes) {
    const start = context.currentTime + delay, end = start + duration;
    const oscillator = context.createOscillator(), gain = context.createGain();
    oscillator.type = 'sine'; oscillator.frequency.value = frequency;
    gain.gain.setValueAtTime(0.0001, start); gain.gain.linearRampToValueAtTime(.12, start + .025);
    gain.gain.setValueAtTime(.12, end - .04); gain.gain.linearRampToValueAtTime(.0001, end);
    oscillator.connect(gain); gain.connect(context.destination);
    const node = {oscillator, gain}; ringNodes.add(node);
    oscillator.onended = () => { ringNodes.delete(node); try { oscillator.disconnect(); } catch (_) {} try { gain.disconnect(); } catch (_) {} };
    oscillator.start(start); oscillator.stop(end);
  }
}
function stopRinging() {
  // Сразу отключаем даже ноты, запланированные на будущее, не дожидаясь onended.
  ringGeneration++; ringMode = null; clearInterval(ringTimer); ringTimer = null;
  const now = soundContext?.currentTime || 0;
  for (const node of ringNodes) {
    try { node.gain.gain.cancelScheduledValues(now); node.gain.gain.setValueAtTime(0, now); } catch (_) {}
    try { node.oscillator.disconnect(); } catch (_) {}
    try { node.gain.disconnect(); } catch (_) {}
    try { node.oscillator.stop(); } catch (_) {}
  }
  ringNodes.clear();
}
function startRinging(mode) {
  stopRinging(); if (typeof appPreferences !== 'undefined' && !(mode === 'incoming' ? appPreferences.incomingSound : appPreferences.outgoingSound)) return; ringMode = mode;
  const context = ensureSoundContext(); if (!context) return;
  const generation = ringGeneration;
  if (context.state === 'suspended') context.resume().catch(() => {});
  playRingPattern(mode);
  ringTimer = setInterval(() => { if (generation === ringGeneration) playRingPattern(mode); }, mode === 'incoming' ? 1500 : 1200);
}

let callChannel = null, call = null, signalQueue = Promise.resolve(), pendingIce = new Map();
function subscribeCalls() {
  if (callChannel) client.removeChannel(callChannel);
  callChannel = client.channel('call-signals-' + user.id)
    .on('postgres_changes', {event:'INSERT',schema:'public',table:'call_signals',filter:`recipient_id=eq.${user.id}`}, ({new: signal}) => {
      signalQueue = signalQueue.then(() => handleSignal(signal)).catch(error => {
        fail(error);
        if (signal.kind.startsWith('group_')) { if (groupCall?.id === signal.call_id) finishGroupCall(true); }
        else if (call?.id === signal.call_id) finishCall(true);
      });
    }).subscribe();
}
async function sendSignal(kind, payload = {}) {
  if (!call) return;
  const {error} = await client.from('call_signals').insert({room_id:call.roomId,call_id:call.id,sender_id:user.id,recipient_id:call.peerId,kind,payload});
  if (error) throw error;
}
function setCallMinimized(minimized) {
  $('#call-dialog').classList.toggle('minimized', minimized);
  $('#call-toggle').textContent = minimized ? 'Развернуть' : 'Свернуть';
  $('#call-toggle').title = minimized ? 'Развернуть окно звонка' : 'Свернуть окно звонка';
  $('#call-toggle').setAttribute('aria-expanded', String(!minimized));
  syncCallDock();
}
function showCall(name, status, incoming = false) {
  $('#call-name').textContent = name; $('#call-status').textContent = status;
  const other = rooms.find(room => room.id === call?.roomId)?.room_members.find(member => member.user_id !== user?.id)?.profiles;
  $('#call-visual-name').textContent = name; $('#call-video-name').textContent = name;
  $('#call-visual-self-name').textContent = profile?.nickname ? `Вы · ${profile.nickname}` : 'Вы';
  $('#call-visual-self-avatar').innerHTML = avatarContents(profile, profile?.nickname || 'Вы');
  $('#call-visual-self-avatar').style.background = avatarColor(profile?.avatar_color);
  $('#call-visual-avatar').innerHTML = avatarContents(other, name); $('#call-video-avatar').innerHTML = avatarContents(other, name);
  $('#call-visual-avatar').style.background = avatarColor(other?.avatar_color); $('#call-video-avatar').style.background = avatarColor(other?.avatar_color);
  $('#remote-video').classList.add('hidden'); $('#remote-video-placeholder').classList.remove('hidden');
  $('#call-videos').classList.add('hidden'); $('#call-visual').classList.remove('hidden');
  $('#call-accept').classList.toggle('hidden', !incoming); $('#call-mute').classList.toggle('hidden', incoming);
  $('#call-mute').textContent = '🎙'; $('#call-mute').title = 'Выключить микрофон'; $('#call-mute').setAttribute('aria-label', 'Выключить микрофон');
  $('#call-hangup').textContent = incoming ? 'Отклонить' : 'Завершить';
  if (!$('#call-dialog').open) {
    setCallMinimized(false);
    $('#call-dialog').show();
  }
  syncCallDock(); syncSidebarCall();
}
async function setupPeer(video) {
  if (!navigator.mediaDevices?.getUserMedia) throw new Error('Для звонков откройте сайт по HTTPS и разрешите доступ к устройствам.');
  const current = call;
  const stream = await navigator.mediaDevices.getUserMedia(callMediaConstraints(video));
  if (call !== current) { stream.getTracks().forEach(t => t.stop()); return null; }
  current.stream = stream; syncSidebarCall();
  const iceServers = await getIceServers();
  if (call !== current) { stream.getTracks().forEach(t => t.stop()); return null; }
  const pc = new RTCPeerConnection({iceServers}); current.pc = pc;
  stream.getTracks().forEach(track => pc.addTrack(track, stream));
  $('#local-video').srcObject = stream; $('#call-videos').classList.toggle('hidden', !video); $('#call-visual').classList.toggle('hidden', video);
  pc.ontrack = event => {
    if (call !== current || !event.streams[0]) return;
    stopRinging(); const remote = event.streams[0];
    if (video) {
      $('#remote-video').srcObject = remote; configureAudioOutput($('#remote-video'));
      if (event.track?.kind === 'video') { $('#remote-video-placeholder').classList.add('hidden'); $('#remote-video').classList.remove('hidden'); }
    } else { $('#remote-audio').srcObject = remote; configureAudioOutput($('#remote-audio')); }
  };
  pc.onicecandidate = event => { if (event.candidate && call === current) sendSignal('ice', event.candidate.toJSON()).catch(fail); };
  pc.onconnectionstatechange = () => {
    if (call !== current) return;
    if (pc.connectionState === 'connected') { stopRinging(); clearTimeout(current.timer); $('#call-status').textContent = 'На связи'; syncSidebarCall(); }
    if (pc.connectionState === 'failed') { notify('Не удалось соединиться. Возможно, требуется TURN-сервер.'); finishCall(true); }
    if (pc.connectionState === 'disconnected') { $('#call-status').textContent = 'Связь прервалась, переподключение...'; syncSidebarCall(); }
  };
  return pc;
}
function startCallTimer(current) { clearTimeout(current.timer); current.timer = setTimeout(() => { if (call === current) { notify('Нет ответа на звонок.'); finishCall(true, 'timeout'); } }, 60000); }
async function beginCall(video) {
  if (call || groupCall) return notify('Сначала завершите текущий звонок.');
  const room = activeRoom, other = room?.room_members.find(m => m.user_id !== user.id);
  if (!room || room.type !== 'direct' || !other) return;
  call = {id:crypto.randomUUID(),roomId:room.id,peerId:other.user_id,video,ice:[],stream:null,pc:null};
  const current = call; showCall(room.displayName, 'Звоним...'); startCallTimer(current);
  try {
    const pc = await setupPeer(video); if (!pc || call !== current) return;
    const offer = await pc.createOffer(); await pc.setLocalDescription(offer);
    if (call === current) {
      await sendSignal('offer', {sdp:pc.localDescription.toJSON(),video});
      if (call === current && !current.answered) startRinging('outgoing');
    }
  } catch (error) { if (call === current) { fail(error); finishCall(true); } }
}
async function applyIce(current = call) {
  if (call !== current || !current?.pc?.remoteDescription) return;
  while (call === current && current.ice.length) await current.pc.addIceCandidate(current.ice.shift());
}
async function handleSignal(signal) {
  if (!user || signal.recipient_id !== user.id || Date.now() - new Date(signal.created_at).getTime() > 120000) return;
  if (signal.kind.startsWith('group_')) return handleGroupSignal(signal);
  if (signal.kind === 'ice' && (!call || call.id !== signal.call_id)) {
    // ICE может прийти до offer. Храним ограниченный буфер недолго.
    if (!pendingIce.has(signal.call_id)) { if (pendingIce.size >= 20) pendingIce.delete(pendingIce.keys().next().value); pendingIce.set(signal.call_id, []); setTimeout(() => pendingIce.delete(signal.call_id), 120000); }
    const list = pendingIce.get(signal.call_id); if (list.length < 100) list.push(signal.payload); return;
  }
  if (signal.kind === 'offer') {
    if (call || groupCall) {
      // Повторная доставка того же offer не должна отклонять текущий звонок.
      if (call && call.id === signal.call_id && call.peerId === signal.sender_id && call.roomId === signal.room_id) return;
      // Не прерываем существующий звонок, но сообщаем второму абоненту, что занято.
      const {error} = await client.from('call_signals').insert({room_id:signal.room_id,call_id:signal.call_id,sender_id:user.id,recipient_id:signal.sender_id,kind:'decline',payload:{reason:'busy'}});
      if (error) throw error;
      return;
    }
    const room = rooms.find(r => r.id === signal.room_id && r.type === 'direct' && r.room_members.some(m => m.user_id === signal.sender_id));
    if (!room) return;
    call = {id:signal.call_id,roomId:signal.room_id,peerId:signal.sender_id,video:signal.payload.video === true,offer:signal.payload.sdp,ice:pendingIce.get(signal.call_id) || [],stream:null,pc:null};
    pendingIce.delete(signal.call_id); showCall(room.displayName, call.video ? 'Входящий видеозвонок' : 'Входящий аудиозвонок', true); startRinging('incoming'); startCallTimer(call); return;
  }
  if (!call || call.id !== signal.call_id || call.peerId !== signal.sender_id || call.roomId !== signal.room_id) return;
  if (signal.kind === 'ice') { if (call.ice.length < 100) call.ice.push(signal.payload); await applyIce(); }
  if (signal.kind === 'answer' && call.pc) { const current = call; current.answered = true; stopRinging(); await current.pc.setRemoteDescription(signal.payload); await applyIce(current); if (call !== current) return; $('#call-status').textContent = 'Соединение...'; syncSidebarCall(); }
  if (signal.kind === 'hangup' || signal.kind === 'decline') {
    const reasons = {busy:'Собеседник сейчас занят другим звонком.', declined:'Собеседник отклонил звонок.', timeout:'Собеседник не ответил.', failed:'Собеседнику не удалось принять звонок.'};
    notify(signal.kind === 'decline' ? (reasons[signal.payload?.reason] || 'Звонок отклонён или абонент занят.') : 'Звонок завершён.'); finishCall(false);
  }
}
async function acceptCall() {
  if (!call?.offer || call.accepting) return;
  const current = call; current.accepting = true; clearTimeout(current.timer); stopRinging();
  $('#call-accept').classList.add('hidden'); $('#call-mute').classList.remove('hidden'); $('#call-hangup').textContent = 'Завершить'; $('#call-status').textContent = 'Соединение...'; syncSidebarCall();
  try {
    const pc = await setupPeer(current.video); if (!pc || call !== current) return;
    await pc.setRemoteDescription(current.offer); if (call !== current) return; await applyIce();
    if (call !== current) return; const answer = await pc.createAnswer(); if (call !== current) return; await pc.setLocalDescription(answer);
    if (call === current) await sendSignal('answer', pc.localDescription.toJSON());
  } catch (error) { if (call === current) { fail(error); finishCall(true, 'failed'); } }
}
function finishCall(tellPeer, reason = 'declined') {
  stopRinging();
  if (!call) return;
  const old = call;
  if (tellPeer && user) sendSignal(old.offer && !old.pc ? 'decline' : 'hangup', {reason}).catch(console.error);
  call = null; clearTimeout(old.timer); old.pc?.close(); old.stream?.getTracks().forEach(track => track.stop());
  $('#local-video').srcObject = null; $('#remote-video').srcObject = null; $('#remote-audio').srcObject = null;
  $('#call-videos').classList.add('hidden'); if ($('#call-dialog').open) $('#call-dialog').close(); syncCallDock(); syncSidebarCall();
}
$('#audio-call').addEventListener('click', () => activeRoom?.type === 'group' ? beginGroupCall(false) : beginCall(false));
$('#video-call').addEventListener('click', () => activeRoom?.type === 'group' ? beginGroupCall(true) : beginCall(true));
$('#call-toggle').addEventListener('click', () => setCallMinimized(!$('#call-dialog').classList.contains('minimized')));
$('#call-accept').addEventListener('click', acceptCall);
$('#call-hangup').addEventListener('click', () => finishCall(true));
$('#call-dialog').addEventListener('cancel', e => { e.preventDefault(); finishCall(true); });
$('#call-mute').addEventListener('click', () => { const track = call?.stream?.getAudioTracks()[0]; if (!track) return; track.enabled = !track.enabled; $('#call-mute').textContent = track.enabled ? '🎙' : '🔇'; $('#call-mute').title = track.enabled ? 'Выключить микрофон' : 'Включить микрофон'; $('#call-mute').setAttribute('aria-label', $('#call-mute').title); syncSidebarCall(); });

// Располагаем немодальное окно над зарезервированной областью в текущем чате.
// Само окно не переносится в DOM: это сохраняет аудио/видеопотоки во время навигации.
function positionDockedCall() {
  const dialog = document.querySelector('#call-dialog.docked, #group-call-dialog.docked');
  const stage = $('#call-stage'); if (!dialog || stage.classList.contains('hidden')) return;
  const rect = stage.getBoundingClientRect();
  dialog.style.setProperty('--dock-top', `${rect.top}px`); dialog.style.setProperty('--dock-left', `${rect.left}px`);
  dialog.style.setProperty('--dock-width', `${rect.width}px`); dialog.style.setProperty('--dock-height', `${rect.height}px`);
}
function syncCallDock() {
  const active = groupCall || call;
  const dialog = groupCall ? $('#group-call-dialog') : (call ? $('#call-dialog') : null);
  const inChat = active && activeRoom?.id === active.roomId && $('#app').classList.contains('chat-open') && !$('#chat').classList.contains('hidden');
  const docked = Boolean(inChat && dialog?.open && !dialog.classList.contains('minimized'));
  $('#call-dialog').classList.toggle('docked', docked && dialog === $('#call-dialog'));
  $('#group-call-dialog').classList.toggle('docked', docked && dialog === $('#group-call-dialog'));
  $('#call-stage').classList.toggle('hidden', !docked);
  if (docked) positionDockedCall();
}
window.addEventListener('resize', () => { syncCallDock(); });
window.addEventListener('scroll', positionDockedCall, {passive:true});
window.visualViewport?.addEventListener('resize', positionDockedCall);
if (window.ResizeObserver) new ResizeObserver(positionDockedCall).observe($('#call-stage'));

// Групповые звонки: mesh WebRTC для групп с максимум четырьмя участниками.
// Параметры интерфейса и уведомлений сохраняются только на устройстве.
const defaultAppPreferences={messageSize:13,compact:false,showTime:true,reduceMotion:false,incomingSound:true,outgoingSound:true,messageNotifications:false,highContrast:false,alwaysActions:false,timeFormat:'24',theme:'burgundy',memberPanelWidth:'normal',roundAvatars:true,showBanners:true,showCommunityDescription:true,showCommunityTraits:true,showImagePreviews:true,sendMode:'enter',alwaysCharacterCount:false};
let appPreferences={...defaultAppPreferences};
try {const stored=JSON.parse(localStorage.getItem('vste-app-preferences')||'{}');for(const key of ['compact','showTime','reduceMotion','incomingSound','outgoingSound','messageNotifications','highContrast','alwaysActions','roundAvatars','showBanners','showCommunityDescription','showCommunityTraits','showImagePreviews','alwaysCharacterCount'])if(typeof stored[key]==='boolean')appPreferences[key]=stored[key];if(['enter','modifier'].includes(stored.sendMode))appPreferences.sendMode=stored.sendMode;if(['burgundy','charcoal','midnight'].includes(stored.theme))appPreferences.theme=stored.theme;if(['narrow','normal','wide'].includes(stored.memberPanelWidth))appPreferences.memberPanelWidth=stored.memberPanelWidth;if(['12','24'].includes(stored.timeFormat))appPreferences.timeFormat=stored.timeFormat;if(Number.isFinite(stored.messageSize))appPreferences.messageSize=Math.max(12,Math.min(20,Math.round(stored.messageSize)));}catch(_){}
function saveAppPreferences(){try{localStorage.setItem('vste-app-preferences',JSON.stringify(appPreferences));}catch(_){}}
function applyAppPreferences(){document.documentElement.style.setProperty('--message-font-size',`${appPreferences.messageSize}px`);document.body.classList.toggle('compact-messages',appPreferences.compact);document.body.classList.toggle('hide-message-time',!appPreferences.showTime);document.body.classList.toggle('reduce-motion',appPreferences.reduceMotion);document.body.classList.toggle('high-contrast',appPreferences.highContrast);document.body.classList.toggle('always-message-actions',appPreferences.alwaysActions);for(const theme of ['charcoal','midnight'])document.body.classList.toggle('theme-'+theme,appPreferences.theme===theme);for(const width of ['narrow','wide'])document.body.classList.toggle('member-panel-'+width,appPreferences.memberPanelWidth===width);for(const [className,key,invert] of [['square-avatars','roundAvatars',true],['hide-banners','showBanners',true],['hide-community-description','showCommunityDescription',true],['hide-community-traits','showCommunityTraits',true]])document.body.classList.toggle(className,invert?!appPreferences[key]:appPreferences[key]);$('#interface-theme').value=appPreferences.theme;$('#member-panel-width').value=appPreferences.memberPanelWidth;$('#time-format').value=appPreferences.timeFormat;$('#message-size').value=appPreferences.messageSize;$('#message-size-value').textContent=appPreferences.messageSize+' px';for(const [id,key] of [['#compact-messages','compact'],['#show-message-time','showTime'],['#reduce-motion','reduceMotion'],['#high-contrast','highContrast'],['#always-message-actions','alwaysActions'],['#incoming-sound','incomingSound'],['#outgoing-sound','outgoingSound'],['#message-notifications','messageNotifications'],['#round-avatars','roundAvatars'],['#show-banners','showBanners'],['#show-community-description','showCommunityDescription'],['#show-community-traits','showCommunityTraits'],['#show-image-previews','showImagePreviews']])$(id).checked=appPreferences[key];}
function updateComposerCounter(){const input=$('#message-input'),counter=$('#message-character-count'),length=input.value.length,limit=input.maxLength;counter.textContent=`${length} / ${limit}`;counter.classList.toggle('hidden',!appPreferences.alwaysCharacterCount && length<Math.floor(limit*0.9));counter.classList.toggle('near-limit',length>=limit);counter.setAttribute('aria-label',`${window.VsteI18n?.t('Символов') || 'Символов'}: ${length} / ${limit}`);}
function updateComposerPreferences(){
 $('#composer-send-mode').value=appPreferences.sendMode;$('#composer-always-count').checked=appPreferences.alwaysCharacterCount;
 const label=appPreferences.sendMode==='modifier'?'Ctrl/⌘+Enter — отправить, Enter — новая строка':'Enter — отправить, Shift+Enter — новая строка';
 $('#composer-key-hint').textContent=window.VsteI18n?.t(label) || label;updateComposerCounter();
}
$('#composer-send-mode').addEventListener('change',()=>{const value=$('#composer-send-mode').value;appPreferences.sendMode=['enter','modifier'].includes(value)?value:'enter';saveAppPreferences();updateComposerPreferences();});
$('#composer-always-count').addEventListener('change',()=>{appPreferences.alwaysCharacterCount=$('#composer-always-count').checked;saveAppPreferences();updateComposerPreferences();});
$('#reset-composer-settings').addEventListener('click',()=>{appPreferences.sendMode=defaultAppPreferences.sendMode;appPreferences.alwaysCharacterCount=defaultAppPreferences.alwaysCharacterCount;saveAppPreferences();updateComposerPreferences();});
document.addEventListener('vste-language-changed',updateComposerPreferences);
$('#message-size').addEventListener('input',()=>{appPreferences.messageSize=Number($('#message-size').value);applyAppPreferences();saveAppPreferences();});
for(const [id,key] of [['#compact-messages','compact'],['#show-message-time','showTime'],['#reduce-motion','reduceMotion'],['#high-contrast','highContrast'],['#always-message-actions','alwaysActions'],['#incoming-sound','incomingSound'],['#outgoing-sound','outgoingSound'],['#message-notifications','messageNotifications'],['#round-avatars','roundAvatars'],['#show-banners','showBanners'],['#show-community-description','showCommunityDescription'],['#show-community-traits','showCommunityTraits'],['#show-image-previews','showImagePreviews']])$(id).addEventListener('change',()=>{appPreferences[key]=$(id).checked;if(key==='messageNotifications' && appPreferences[key] && (!window.Notification || Notification.permission!=='granted')) {appPreferences[key]=false;notify('Сначала разрешите уведомления браузера.');}if((key==='incomingSound' && ringMode==='incoming' && !appPreferences[key])||(key==='outgoingSound' && ringMode==='outgoing' && !appPreferences[key]))stopRinging();applyAppPreferences();saveAppPreferences();if(key==='showImagePreviews' && activeRoom){lastMessageRender=null;loadMessages(activeRoom.id).catch(console.error);}});
for(const [id,key] of [['#interface-theme','theme'],['#member-panel-width','memberPanelWidth']])$(id).addEventListener('change',()=>{appPreferences[key]=$(id).value;applyAppPreferences();saveAppPreferences();});
$('#reset-appearance').addEventListener('click',()=>{for(const key of ['messageSize','compact','alwaysActions','theme','memberPanelWidth','roundAvatars','showBanners','showCommunityDescription','showCommunityTraits','showImagePreviews'])appPreferences[key]=defaultAppPreferences[key];applyAppPreferences();saveAppPreferences();if(activeRoom){lastMessageRender=null;loadMessages(activeRoom.id).catch(console.error);}});
document.querySelectorAll('.close-settings').forEach(b=>b.addEventListener('click',()=>$('#profile-dialog').close()));
function updateNotificationPermission(){const permission=window.Notification?.permission;$('#notification-permission').textContent=!window.Notification?'Браузер не поддерживает уведомления.':permission==='granted'?'Уведомления разрешены.':permission==='denied'?'Уведомления заблокированы в настройках браузера.':'Разрешение ещё не запрошено.';$('#request-notifications').disabled=!window.Notification || permission==='granted' || permission==='denied';}
$('#request-notifications').addEventListener('click',async()=>{if(!window.Notification)return;try{const result=await Notification.requestPermission();if(result==='granted'){appPreferences.messageNotifications=true;saveAppPreferences();applyAppPreferences();}updateNotificationPermission();}catch(error){fail(error);}});
// Локальное отключение уведомлений не меняет права и не заглушает звонки.
let notificationScope=null;
function notificationMuteKey(){return user?.id ? 'vste-notification-mutes:'+user.id : null;}
function readNotificationMutes(){try{const key=notificationMuteKey(),value=key && JSON.parse(localStorage.getItem(key)||'{}');return value && typeof value==='object' && !Array.isArray(value)?value:{};}catch(_){return {};}}
function getNotificationMute(mutes,scope,id){const value=mutes[scope+':'+id];return value===0 || (typeof value==='number' && Number.isFinite(value) && value>Date.now()) ? value : null;}
function isNotificationMuted(roomId){const mutes=readNotificationMutes();if(getNotificationMute(mutes,'room',roomId)!==null)return true;const community=communities.find(c=>(c.channels || []).includes(roomId));return !!community && getNotificationMute(mutes,'community',community.id)!==null;}
function openNotificationScope(scope,id){if(!user || !id || !['room','community'].includes(scope))return;const item=scope==='room'?rooms.find(r=>r.id===id):communities.find(c=>c.id===id);if(!item)return;notificationScope={scope,id,userId:user.id};$('#notification-scope-title').textContent=scope==='room'?'Уведомления чата':'Уведомления сообщества';$('#notification-scope-name').textContent=item.displayName || item.name || 'Без названия';const mute=getNotificationMute(readNotificationMutes(),scope,id);$('#notification-scope-current').textContent=(mute===0?'Сейчас отключены до включения.':mute!==null?`Сейчас отключены до ${new Date(mute).toLocaleString()}.`:'Сейчас не отключены для этого раздела.')+(scope==='room' && isNotificationMuted(id) && mute===null?' Уведомления также отключены для сообщества.':'');$('#notification-scope-duration').value=mute!==null?'keep':'on';if(!$('#notification-scope-dialog').open)$('#notification-scope-dialog').showModal();}
$('#room-notification-open').addEventListener('click',()=>{if(activeRoom)openNotificationScope('room',activeRoom.id);});
$('#notification-scope-close').addEventListener('click',()=>$('#notification-scope-dialog').close());
$('#notification-scope-dialog').addEventListener('close',()=>{notificationScope=null;});
$('#notification-scope-form').addEventListener('submit',e=>{e.preventDefault();const selected=notificationScope;if(!selected || user?.id!==selected.userId)return;const item=selected.scope==='room'?rooms.find(r=>r.id===selected.id):communities.find(c=>c.id===selected.id);if(!item)return notify('Этот раздел больше недоступен.');const duration=$('#notification-scope-duration').value;if(duration==='keep'){$('#notification-scope-dialog').close();return;}const periods={'1h':3600000,'8h':28800000,'24h':86400000},key=notificationMuteKey(),mutes=readNotificationMutes(),entry=selected.scope+':'+selected.id;if(duration==='on')delete mutes[entry];else if(duration==='forever')mutes[entry]=0;else if(Object.hasOwn(periods,duration))mutes[entry]=Date.now()+periods[duration];else return;try{localStorage.setItem(key,JSON.stringify(mutes));}catch(_){return notify('Не удалось сохранить настройку в браузере.');}$('#notification-scope-dialog').close();notify('Настройки уведомлений сохранены.');});
const recentNotifiedMessages=new Set();
function maybeNotifyMessage(message){if(typeof isNotificationMuted==='function' && message?.room_id && isNotificationMuted(message.room_id))return;if(!appPreferences.messageNotifications || !document.hidden || !window.Notification || Notification.permission!=='granted' || !user || !message?.id || message.sender_id===user.id || !rooms.some(r=>r.id===message.room_id) || recentNotifiedMessages.has(message.id))return;recentNotifiedMessages.add(message.id);if(recentNotifiedMessages.size>200)recentNotifiedMessages.delete(recentNotifiedMessages.values().next().value);try{const alert=new Notification('Точка',{body:'Новое сообщение',tag:`message-${message.id}`});alert.onclick=()=>{window.focus();alert.close();};}catch(error){console.warn('Уведомление не показано',error);}}
applyAppPreferences();updateComposerPreferences();
let cameraTestStream=null,cameraTestVersion=0;
function stopCameraTest(){++cameraTestVersion;cameraTestStream?.getTracks().forEach(t=>t.stop());cameraTestStream=null;$('#camera-preview').srcObject=null;$('#camera-preview').classList.add('hidden');$('#camera-test').textContent='Проверить камеру';}
$('#camera-test').addEventListener('click',async()=>{if(cameraTestStream){stopCameraTest();return;}if(!navigator.mediaDevices?.getUserMedia)return notify('Для проверки камеры откройте сайт по HTTPS.');const version=++cameraTestVersion;$('#camera-test').disabled=true;try{const stream=await navigator.mediaDevices.getUserMedia({audio:false,video:callMediaConstraints(true).video});if(version!==cameraTestVersion || !$('#profile-dialog').open || $('#voice-settings').classList.contains('hidden')){stream.getTracks().forEach(t=>t.stop());return;}cameraTestStream=stream;$('#camera-preview').srcObject=stream;$('#camera-preview').classList.remove('hidden');$('#camera-test').textContent='Остановить камеру';$('#camera-status').textContent='Изображение видно только вам и не записывается.';await listVoiceDevices();}catch(error){if(version===cameraTestVersion){stopCameraTest();fail(error);}}finally{$('#camera-test').disabled=false;}});

// Блокировки и проверка возможности личного общения на сервере.
const contactPermissionVersions = new Map();
async function refreshDirectPermission(roomId) {
  if (!roomId || !user || !rooms.some(r=>r.id===roomId && r.type==='direct')) return;
  const uid=user.id, version=(contactPermissionVersions.get(roomId)||0)+1;contactPermissionVersions.set(roomId,version);
  const {data,error}=await client.rpc('direct_contact_allowed',{p_room_id:roomId});
  if (!user || user.id!==uid || contactPermissionVersions.get(roomId)!==version) return;
  if (error) { if (!['PGRST202','42883'].includes(error.code)) console.warn(error); return; }
  if (activeRoom?.id===roomId) {directPermission={roomId,allowed:data===true};updateChatHeader();}
  if (data!==true && call?.roomId===roomId) {finishCall(false);notify('Личное общение недоступно.');}
}
async function refreshContactPermissions(){const ids=new Set([activeRoom?.id,call?.roomId].filter(Boolean));await Promise.all([...ids].map(refreshDirectPermission));}
function updateCardBlockButton(){const button=$('#user-card-block');const available=blocksAvailable && selectedCardId && selectedCardId!==user?.id;button.classList.toggle('hidden',!available);if(available){const blocked=blockedUsers.some(p=>p.id===selectedCardId);button.textContent=blocked?'Разблокировать':'Заблокировать';}}
function renderBlocks(){const container=$('#blocked-list'),notice=$('#blocked-notice');if(!blocksAvailable){container.replaceChildren();notice.textContent='Для блокировок выполните обновлённый setup_all.sql в Supabase.';return;}notice.textContent=blockedUsers.length?'':'Заблокированных пользователей нет.';container.innerHTML=blockedUsers.map(p=>`<div class="blocked-row"><span class="avatar blocked-avatar" style="background:${avatarColor(p.avatar_color)}">${avatarContents(p,p.nickname)}</span><span class="blocked-name"><strong>${escapeHTML(p.nickname)}</strong><small>${escapeHTML(usernameLabel(p.username))}</small></span><button type="button" class="member-action" data-unblock-id="${escapeHTML(p.id)}">Разблокировать</button></div>`).join('');}
async function loadBlocks(){if(!user)return;const uid=user.id,version=++blocksVersion;const {data,error}=await client.rpc('list_my_blocks');if(error && !['PGRST202','42883'].includes(error.code))throw error;const list=error?[]:(data||[]);await Promise.all(list.map(resolveAvatar));if(!user||user.id!==uid||version!==blocksVersion)return;blockedUsers=list;blocksAvailable=!error;renderBlocks();updateCardBlockButton();}
async function changeBlock(id,unblock,button){if(!user||!id||!blocksAvailable)return;if(!window.confirm(unblock?'Разблокировать пользователя? Дружба автоматически не восстановится.':'Заблокировать пользователя? Дружба и заявки будут удалены. История личной переписки сохранится. В общих группах и сообществах вы по-прежнему сможете общаться.'))return;setBusy(button,true);try{const {error}=await client.rpc(unblock?'unblock_user':'block_user',{p_target:id});if(error)throw error;await Promise.all([loadBlocks(),loadFriends(),refreshContactPermissions()]);notify(unblock?'Пользователь разблокирован.':'Пользователь заблокирован.');}catch(error){fail(error);}finally{setBusy(button,false);}}
$('#user-card-block').addEventListener('click',()=>{if(selectedCardId)changeBlock(selectedCardId,blockedUsers.some(p=>p.id===selectedCardId),$('#user-card-block'));});
$('#blocked-list').addEventListener('click',e=>{const button=e.target.closest('[data-unblock-id]');if(button)changeBlock(button.dataset.unblockId,true,button);});

// Профили и локальные настройки устройств (без передачи deviceId на сервер).
let voiceSettings = {input:'',output:'',camera:'',volume:100,noise:true,echo:true,gain:true};
try { const saved=JSON.parse(localStorage.getItem('vste-voice-settings') || '{}'); for (const key of ['input','output','camera']) if (typeof saved[key]==='string' && saved[key].length<512) voiceSettings[key]=saved[key]; for (const key of ['noise','echo','gain']) if (typeof saved[key]==='boolean') voiceSettings[key]=saved[key]; if (Number.isFinite(saved.volume)) voiceSettings.volume=Math.max(0,Math.min(100,saved.volume)); } catch (_) {}
let micTestStream=null, micTestContext=null, micTestFrame=null, micTestVersion=0, profileCardVersion=0;
function saveVoiceSettings() { try { localStorage.setItem('vste-voice-settings',JSON.stringify(voiceSettings)); } catch (_) {} }
function callMediaConstraints(video) { return {audio:{...(voiceSettings.input ? {deviceId:{exact:voiceSettings.input}} : {}),noiseSuppression:voiceSettings.noise,echoCancellation:voiceSettings.echo,autoGainControl:voiceSettings.gain},video:video ? (voiceSettings.camera ? {deviceId:{exact:voiceSettings.camera}} : true) : false}; }
function configureAudioOutput(element) { element.volume=voiceSettings.volume/100; if (typeof element.setSinkId==='function') element.setSinkId(voiceSettings.output || '').catch(error=>{console.warn('Не удалось выбрать динамик',error); notify('Не удалось выбрать динамик: проверьте разрешение и настройки браузера.');}); }
function refreshAudioOutputs() { document.querySelectorAll('#remote-video,#remote-audio,#group-remote-media video,#group-remote-media audio').forEach(configureAudioOutput); }
function stopMicTest() { ++micTestVersion; if (micTestFrame!==null) cancelAnimationFrame(micTestFrame); micTestFrame=null; micTestStream?.getTracks().forEach(t=>t.stop()); micTestStream=null; if(micTestContext) micTestContext.close().catch(()=>{}); micTestContext=null; $('#voice-meter').value=0; $('#voice-test').textContent='Проверить микрофон'; }
async function listVoiceDevices() {
  if (!navigator.mediaDevices?.enumerateDevices) { $('#voice-test-status').textContent='Устройства недоступны: откройте сайт по HTTPS в поддерживаемом браузере.'; return; }
  const devices=await navigator.mediaDevices.enumerateDevices();
  for (const [kind,id,key] of [['audioinput','#voice-input','input'],['audiooutput','#voice-output','output'],['videoinput','#voice-camera','camera']]) {
    const select=$(id); select.replaceChildren(new Option('По умолчанию',''));
    const list=devices.filter(d=>d.kind===kind); list.forEach((d,i)=>select.add(new Option(d.label || `${kind==='audioinput'?'Микрофон':kind==='audiooutput'?'Динамик':'Камера'} ${i+1}`,d.deviceId)));
    if (voiceSettings[key] && !list.some(d=>d.deviceId===voiceSettings[key])) select.add(new Option('Ранее выбранное устройство (недоступно)',voiceSettings[key]));
    select.value=voiceSettings[key];
  }
  const output=$('#voice-output'); output.disabled=typeof HTMLMediaElement.prototype.setSinkId!=='function';
  $('#voice-output-hint').textContent=output.disabled?'Выбор динамика не поддерживается этим браузером; используется системное устройство.':'Для выбора динамика браузер может запросить разрешение.';
}
function showSettingsTab(tab) { for (const [name,selector] of [['profile','#profile-form'],['voice','#voice-settings'],['appearance','#appearance-settings'],['composer','#composer-settings'],['notifications','#notification-settings'],['account','#account-settings'],['security','#security-settings'],['privacy','#privacy-settings'],['accessibility','#accessibility-settings'],['time','#time-settings']]) $(selector).classList.toggle('hidden',tab!==name); document.querySelectorAll('[data-settings-tab]').forEach(b=>{b.classList.toggle('active',b.dataset.settingsTab===tab);b.setAttribute('aria-pressed',String(b.dataset.settingsTab===tab));}); if (tab==='voice') listVoiceDevices().catch(console.warn); else {stopMicTest();stopCameraTest();} if(tab==='notifications') updateNotificationPermission(); if(tab==='account') updateAccountInfo(); if(tab==='privacy') loadBlocks().catch(console.error); if(tab!=='security') {$('#password-change-form').reset();$('#password-change-form').classList.add('hidden');$('#password-change-open').setAttribute('aria-expanded','false');} if(tab!=='account') {$('#email-change-form').reset();$('#email-change-form').classList.add('hidden');$('#account-email-edit').setAttribute('aria-expanded','false');$('#account-email').type='password';} }
function updateAccountInfo() { if (!user || !profile) return; $('#account-name').textContent=profile.nickname; $('#account-handle').textContent=usernameLabel(profile.username); $('#account-email').value=user.email || 'Не указан'; $('#account-email').type='password'; $('#account-email-visibility').textContent='Показать'; $('#account-email-visibility').setAttribute('aria-pressed','false'); $('#account-id').value=user.id; $('#account-created').textContent=formatProfileDate(user.created_at); $('#account-last-signin').textContent=formatProfileDate(user.last_sign_in_at); }
$('#account-edit').addEventListener('click',()=>openSettings('profile').catch(fail));
$('#export-profile').addEventListener('click',()=>{if(!user || !profile)return;const fields=['id','nickname','username','bio','status_text','pronouns','banner_color','avatar_color','accent_color','created_at'];const data=Object.fromEntries(fields.filter(k=>profile[k]!==undefined).map(k=>[k,profile[k]]));try{const url=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:'application/json'})),link=document.createElement('a');link.href=url;link.download='tochka-profile.json';document.body.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),60000);notify('Копия профиля подготовлена.');}catch(error){fail(error);}});

$('#account-email-visibility').addEventListener('click',()=>{const input=$('#account-email'),show=input.type==='password';input.type=show?'text':'password';$('#account-email-visibility').textContent=show?'Скрыть':'Показать';$('#account-email-visibility').setAttribute('aria-pressed',String(show));});
$('#account-email-edit').addEventListener('click',()=>{const form=$('#email-change-form'),show=form.classList.contains('hidden');form.classList.toggle('hidden',!show);$('#account-email-edit').setAttribute('aria-expanded',String(show));if(show)$('#new-account-email').focus();else form.reset();});
$('#password-change-open').addEventListener('click',()=>{const form=$('#password-change-form'),show=form.classList.contains('hidden');form.classList.toggle('hidden',!show);$('#password-change-open').setAttribute('aria-expanded',String(show));if(show)$('#new-password').focus();else form.reset();});

$('#settings-logout').addEventListener('click',()=>{if(window.confirm('Выйти из аккаунта на этом устройстве?')) $('#logout').click();});
$('#copy-account-id').addEventListener('click',async()=>{try{if(!navigator.clipboard?.writeText)throw new Error('Копирование недоступно. Выделите ID и скопируйте вручную.');await navigator.clipboard.writeText(user.id);notify('ID скопирован.');}catch(error){fail(error);}});
$('#email-change-form').addEventListener('submit',async e=>{e.preventDefault();if(!user)return;const form=e.currentTarget,email=$('#new-account-email').value.trim();if(!email || email.toLowerCase()===(user.email||'').toLowerCase())return notify('Введите новую почту.');if(!window.confirm(`Отправить запрос на смену почты на ${email}? Подтверждение зависит от настроек Supabase.`))return;const uid=user.id,button=form.querySelector('button[type="submit"]');setBusy(button,true);try{const {data,error}=await client.auth.updateUser({email});if(error)throw error;if(user?.id===uid && data?.user)user=data.user;form.reset();updateAccountInfo();notify('Запрос отправлен. Проверьте старую и новую почту — подтверждение зависит от настроек проекта.');}catch(error){fail(error);}finally{setBusy(button,false);}});
$('#password-change-form').addEventListener('submit',async e=>{e.preventDefault();if(!user)return;const form=e.currentTarget,password=$('#new-password').value,confirm=$('#confirm-password').value;if(password.length<8)return notify('Пароль должен содержать не менее 8 символов.');if(password!==confirm)return notify('Пароли не совпадают.');if(!window.confirm('Изменить пароль учётной записи?'))return;const button=form.querySelector('button[type="submit"]');setBusy(button,true);try{const {data,error}=await client.auth.updateUser({password});if(error)throw error;if(data?.user && user?.id===data.user.id)user=data.user;form.reset();notify('Пароль изменён.');}catch(error){fail(error);}finally{setBusy(button,false);}});
$('#logout-other-sessions').addEventListener('click',async()=>{if(!user||!window.confirm('Завершить сеансы на других устройствах?'))return;const button=$('#logout-other-sessions');setBusy(button,true);try{const {error}=await client.auth.signOut({scope:'others'});if(error)throw error;notify('Запрос на завершение других сеансов выполнен.');}catch(error){fail(error);}finally{setBusy(button,false);}});
$('#time-format').addEventListener('change',()=>{appPreferences.timeFormat=$('#time-format').value==='12'?'12':'24';saveAppPreferences();renderRooms();if(activeRoom){lastMessageRender=null;lastMessageContentKey='time-format-changed';loadMessages(activeRoom.id).catch(console.error);}});
$('#settings-open').addEventListener('click',()=>openSettings('appearance').catch(fail));
$('#profile-edit-open').addEventListener('click',()=>openSettings('profile').catch(fail));
$('#save-accent').addEventListener('click',async()=>{if(!user || !profile)return;const button=$('#save-accent'),uid=user.id,color=validColor($('#accent-color').value);setBusy(button,true);try{const {data,error}=await client.from('profiles').update({accent_color:color}).eq('id',uid).select().single();if(error)throw error;if(user?.id===uid){profile={...profile,...data};applyProfile();notify('Цвет интерфейса сохранён.');}}catch(error){fail(error);}finally{setBusy(button,false);}});
document.querySelectorAll('[data-settings-tab]').forEach(b=>b.addEventListener('click',()=>showSettingsTab(b.dataset.settingsTab)));
$('#close-voice-settings').addEventListener('click',()=>$('#profile-dialog').close());
$('#profile-dialog').addEventListener('close',()=>{stopMicTest();stopCameraTest();$('#password-change-form').reset();$('#password-change-form').classList.add('hidden');$('#password-change-open').setAttribute('aria-expanded','false');$('#email-change-form').reset();$('#email-change-form').classList.add('hidden');$('#account-email-edit').setAttribute('aria-expanded','false');$('#account-email').type='password';});
for (const [selector,key] of [['#voice-input','input'],['#voice-output','output'],['#voice-camera','camera']]) $(selector).addEventListener('change',()=>{voiceSettings[key]=$(selector).value;saveVoiceSettings();if(key==='input')stopMicTest();if(key==='camera')stopCameraTest();if(key==='output')refreshAudioOutputs();});
for (const [selector,key] of [['#voice-noise','noise'],['#voice-echo','echo'],['#voice-gain','gain']]) { $(selector).checked=voiceSettings[key]; $(selector).addEventListener('change',()=>{voiceSettings[key]=$(selector).checked;saveVoiceSettings();stopMicTest();}); }
$('#voice-volume').value=voiceSettings.volume; $('#voice-volume-value').textContent=voiceSettings.volume+'%';
$('#voice-volume').addEventListener('input',()=>{voiceSettings.volume=Number($('#voice-volume').value);$('#voice-volume-value').textContent=voiceSettings.volume+'%';saveVoiceSettings();refreshAudioOutputs();});
$('#voice-test').addEventListener('click',async()=>{
  if (micTestStream) { stopMicTest(); return; }
  if (!navigator.mediaDevices?.getUserMedia) return notify('Для проверки откройте сайт по HTTPS и разрешите доступ к микрофону.');
  const version=++micTestVersion; $('#voice-test').disabled=true;
  try {
    const stream=await navigator.mediaDevices.getUserMedia({audio:callMediaConstraints(false).audio,video:false});
    if(version!==micTestVersion || !$('#profile-dialog').open || $('#voice-settings').classList.contains('hidden')) {stream.getTracks().forEach(t=>t.stop());return;}
    micTestStream=stream; const AudioContextClass=window.AudioContext || window.webkitAudioContext; if(!AudioContextClass) throw new Error('Проверка уровня не поддерживается этим браузером.');
    micTestContext=new AudioContextClass(); const analyser=micTestContext.createAnalyser(); analyser.fftSize=1024; micTestContext.createMediaStreamSource(stream).connect(analyser); const data=new Uint8Array(analyser.fftSize);
    const tick=()=>{ if(!micTestStream)return; analyser.getByteTimeDomainData(data); let sum=0;for(const x of data)sum+=((x-128)/128)**2; $('#voice-meter').value=Math.min(1,Math.sqrt(sum/data.length)*4);micTestFrame=requestAnimationFrame(tick); }; tick();
    $('#voice-test').textContent='Остановить проверку';$('#voice-test-status').textContent='Говорите в микрофон: индикатор показывает уровень. Звук не записывается и не отправляется.'; await listVoiceDevices();
  } catch(error) { if(version===micTestVersion){stopMicTest();fail(error);} } finally {$('#voice-test').disabled=false;}
});
function formatProfileDate(date){return date && !Number.isNaN(new Date(date).getTime()) ? new Date(date).toLocaleDateString('ru-RU',{day:'numeric',month:'long',year:'numeric'}) : 'Неизвестно';}
async function showUserCard(id) {
  if(!user || !id)return; const version=++profileCardVersion;
  const {data,error}=await client.from('profiles').select('*').eq('id',id).single(); if(error)throw error; await Promise.all([resolveAvatar(data),resolveBanner(data)]); if(version!==profileCardVersion || !user)return;
  paintBanner($('#user-card-banner'),data.banner_color,data.banner_url);$('#user-card-avatar').style.background=avatarColor(data.avatar_color);$('#user-card-avatar').innerHTML=avatarContents(data,data.nickname);
  $('#user-card-name').textContent=data.nickname;$('#user-card-username').textContent=usernameLabel(data.username);$('#user-card-bio').textContent=data.bio || 'Пока ничего не написано.';
  $('#user-card-pronouns').textContent=data.pronouns || ''; $('#user-card-status').textContent=data.status_text || ''; $('#user-card-status').classList.toggle('hidden',!data.status_text);
  $('#user-card-created').textContent=formatProfileDate(data.created_at);
  selectedCardId=id; $('#user-card-edit').classList.toggle('hidden',id!==user.id); const existing=rooms.some(r=>r.type==='direct' && r.room_members.some(m=>m.user_id===id)); const friend=friends.some(f=>f.id===id && f.status==='friend'); $('#user-card-message').classList.toggle('hidden',id===user.id || (!existing && !friend)); updateCardBlockButton(); if(!$('#user-card-dialog').open)$('#user-card-dialog').showModal();
}
$('#profile-button').addEventListener('click',()=>showUserCard(user?.id).catch(fail));
$('#user-card-close').addEventListener('click',()=>$('#user-card-dialog').close());
$('#user-card-dialog').addEventListener('close',()=>{profileCardVersion++;selectedCardId=null;});
$('#user-card-edit').addEventListener('click',()=>{$('#user-card-dialog').close();openSettings('profile').catch(fail);});
$('#user-card-copy-id').addEventListener('click',async()=>{const id=selectedCardId;if(!id)return;try{if(!navigator.clipboard?.writeText)throw new Error('Копирование недоступно в этом браузере.');await navigator.clipboard.writeText(id);notify('ID скопирован.');}catch(error){fail(error);}});
$('#user-card-message').addEventListener('click',async()=>{const id=selectedCardId,button=$('#user-card-message');if(!id || !user || id===user.id || button.disabled)return;const existing=rooms.find(r=>r.type==='direct' && r.room_members.some(m=>m.user_id===id));if(!existing && !friends.some(f=>f.id===id && f.status==='friend'))return notify('Новый личный чат доступен только друзьям.');setBusy(button,true);try{let roomId=existing?.id;if(!roomId){const {data,error}=await client.rpc('create_room',{p_type:'direct',p_name:'',p_members:[id]});if(error)throw error;roomId=data;await loadRooms();}if(selectedCardId===id && $('#user-card-dialog').open)$('#user-card-dialog').close();await openRoom(roomId);}catch(error){fail(error);}finally{setBusy(button,false);}});

document.addEventListener('click',e=>{const b=e.target.closest('[data-profile-id]');if(b)showUserCard(b.dataset.profileId).catch(fail);});
$('#chat-avatar').addEventListener('click',()=>{if(activeRoom?.type==='direct'){const other=activeRoom.room_members.find(m=>m.user_id!==user.id);if(other)showUserCard(other.user_id).catch(fail);}});


let groupCall = null;
const MAX_GROUP_CALL_MEMBERS = 4;
function createGroupState(room, id, video, initiator, incoming) {
  return {id, roomId:room.id, roomName:room.displayName, video, initiator, incoming, localId:user.id,
    members:room.room_members.map(m => ({id:m.user_id, name:m.profiles?.nickname || 'Участник', profile:m.profiles})),
    joined:false, stream:null, iceServers:null, peers:new Map(), pendingIce:new Map(), declined:new Set(), timer:null};
}
function groupName(g, id) { return g.members.find(m => m.id === id)?.name || 'Участник'; }
async function sendGroupSignal(g, peerId, kind, payload = {}) {
  const {error} = await client.from('call_signals').insert({room_id:g.roomId,call_id:g.id,sender_id:g.localId,recipient_id:peerId,kind,payload});
  if (error) throw error;
}
async function broadcastGroup(g, kind, payload = {}) {
  const members = g.voice ? (g.voiceRoster || []) : g.members;
  await Promise.all(members.filter(m => m.id !== g.localId).map(m => sendGroupSignal(g, m.id, kind, payload)));
}
function setGroupMinimized(value) {
  $('#group-call-dialog').classList.toggle('minimized', value);
  $('#group-call-toggle').textContent = value ? 'Развернуть' : 'Свернуть';
  $('#group-call-toggle').setAttribute('aria-expanded', String(!value));
  syncCallDock();
}
function showGroupCall(g, incoming) {
  $('#group-call-name').textContent = g.roomName;
  $('#group-call-status').textContent = incoming ? (g.video ? 'Входящий групповой видеозвонок' : 'Входящий групповой аудиозвонок') : 'Подключение...';
  $('#group-call-accept').classList.toggle('hidden', !incoming);
  $('#group-call-mute').classList.toggle('hidden', incoming);
  $('#group-call-mute').textContent = '🎙'; $('#group-call-mute').title = 'Выключить микрофон';
  $('#group-call-leave').textContent = incoming ? 'Отклонить' : 'Покинуть';
  $('#group-local-tile').classList.add('hidden'); $('#group-remote-media').replaceChildren();
  setGroupMinimized(false); if (!$('#group-call-dialog').open) $('#group-call-dialog').show(); syncCallDock(); syncSidebarCall();
}
function updateGroupStatus(g) {
  if (groupCall !== g || !g.joined) return;
  const count = 1 + [...g.peers.values()].filter(peer => peer.pc.connectionState === 'connected').length;
  $('#group-call-status').textContent = count > 1 ? `Участников в звонке: ${count}` : 'Ожидаем участников...'; syncSidebarCall();
}
function startGroupTimer(g) {
  g.timer = setTimeout(() => { if (groupCall === g) { notify('Нет ответа на групповой звонок.'); finishGroupCall(true); } }, 60000);
}
async function prepareGroupMedia(g) {
  if (!navigator.mediaDevices?.getUserMedia) throw new Error('Для звонков откройте сайт по HTTPS и разрешите доступ к устройствам.');
  const stream = await navigator.mediaDevices.getUserMedia(callMediaConstraints(g.video));
  if (groupCall !== g) { stream.getTracks().forEach(t => t.stop()); return false; }
  g.stream = stream; g.iceServers = await getIceServers();
  if (groupCall !== g) { stream.getTracks().forEach(t => t.stop()); return false; }
  g.joined = true; $('#group-call-accept').classList.add('hidden'); $('#group-call-mute').classList.remove('hidden');
  $('#group-call-leave').textContent = 'Покинуть';
  $('#group-local-avatar').innerHTML = avatarContents(profile, profile?.nickname || 'Вы');
  $('#group-local-avatar').style.background = avatarColor(profile?.avatar_color);
  $('#group-local-avatar').classList.toggle('hidden', g.video); $('#group-local-video').classList.toggle('hidden', !g.video);
  if (g.video) $('#group-local-video').srcObject = stream;
  $('#group-local-tile').classList.remove('hidden');
  updateGroupStatus(g); return true;
}
async function beginGroupCall(video) {
  if (call || groupCall) return notify('Сначала завершите текущий звонок.');
  const room = activeRoom;
  if (!room || room.type !== 'group') return;
  if (room.room_members.length < 2 || room.room_members.length > MAX_GROUP_CALL_MEMBERS) return notify('Групповой звонок доступен в группах от 2 до 4 участников.');
  const g = createGroupState(room, crypto.randomUUID(), video, user.id, false); groupCall = g;
  showGroupCall(g, false); startGroupTimer(g);
  try {
    if (!await prepareGroupMedia(g)) return;
    await broadcastGroup(g, 'group_invite', {video});
    if (groupCall === g && !g.seenJoined) startRinging('outgoing');
  } catch (error) { if (groupCall === g) { if (error.code === '23514' || error.code === '42501') notify('Для групповых звонков выполните upgrade_group_calls.sql в Supabase.'); else fail(error); finishGroupCall(true); } }
}
function makeGroupPeer(g, peerId) {
  let peer = g.peers.get(peerId); if (peer) return peer;
  if (!g.joined || !g.stream || groupCall !== g) return null;
  const pc = new RTCPeerConnection({iceServers:g.iceServers});
  peer = {pc, offered:false, pending:g.pendingIce.get(peerId) || []}; g.pendingIce.delete(peerId);
  g.peers.set(peerId, peer); g.stream.getTracks().forEach(track => pc.addTrack(track, g.stream));
  pc.onicecandidate = event => { if (event.candidate && groupCall === g) sendGroupSignal(g,peerId,'group_ice',event.candidate.toJSON()).catch(fail); };
  pc.ontrack = event => {
    if (groupCall !== g || !event.streams[0]) return;
    stopRinging();
    let tile = document.getElementById(`group-peer-${peerId}`);
    if (!tile) {
      tile = document.createElement('div'); tile.id = `group-peer-${peerId}`; tile.className = 'group-media-tile';
      const media = document.createElement(g.video ? 'video' : 'audio'); media.autoplay = true; media.playsInline = true; tile.appendChild(media);
      if (!g.video) {
        const member = g.members.find(m => m.id === peerId), avatar = document.createElement('span');
        avatar.className = 'call-visual-avatar group-avatar'; avatar.innerHTML = avatarContents(member?.profile, groupName(g, peerId));
        avatar.style.background = avatarColor(member?.profile?.avatar_color); tile.appendChild(avatar);
      }
      const name = document.createElement('small'); name.textContent = groupName(g, peerId); tile.appendChild(name); $('#group-remote-media').appendChild(tile);
    }
    const remoteMedia = tile.querySelector('video,audio'); remoteMedia.srcObject = event.streams[0]; configureAudioOutput(remoteMedia);
  };
  pc.onconnectionstatechange = () => {
    if (groupCall !== g) return;
    if (pc.connectionState === 'connected') { stopRinging(); clearTimeout(g.timer); updateGroupStatus(g); }
    if (pc.connectionState === 'failed') { notify(`Не удалось соединиться: ${groupName(g,peerId)}. Возможно, нужен TURN-сервер.`); removeGroupPeer(g,peerId); }
  };
  updateGroupStatus(g); return peer;
}
function removeGroupPeer(g, peerId) {
  const peer = g.peers.get(peerId);
  if (peer) { peer.pc.onconnectionstatechange = null; peer.pc.onicecandidate = null; peer.pc.ontrack = null; peer.pc.close(); g.peers.delete(peerId); }
  g.pendingIce.delete(peerId); document.getElementById(`group-peer-${peerId}`)?.remove(); updateGroupStatus(g);
}
async function applyGroupIce(peer) {
  if (!peer.pc.remoteDescription) return;
  while (peer.pending.length) await peer.pc.addIceCandidate(peer.pending.shift());
}
async function maybeOfferGroupPeer(g, peerId) {
  if (groupCall !== g || !g.joined || g.localId >= peerId) return;
  const peer = makeGroupPeer(g,peerId); if (!peer || peer.offered) return;
  peer.offered = true;
  const offer = await peer.pc.createOffer(); await peer.pc.setLocalDescription(offer);
  if (groupCall === g && g.peers.get(peerId) === peer) await sendGroupSignal(g,peerId,'group_offer',peer.pc.localDescription.toJSON());
}
async function handleGroupSignal(signal) {
  if (signal.kind === 'group_invite') {
    if (call || groupCall) {
      if (groupCall && groupCall.id === signal.call_id && groupCall.roomId === signal.room_id && groupCall.initiator === signal.sender_id) return;
      const busy = {roomId:signal.room_id,id:signal.call_id,localId:user.id};
      await sendGroupSignal(busy,signal.sender_id,'group_decline'); return;
    }
    const room = rooms.find(r => r.id === signal.room_id && r.type === 'group' && r.room_members.some(m => m.user_id === signal.sender_id));
    if (!room || room.room_members.length < 2 || room.room_members.length > MAX_GROUP_CALL_MEMBERS) return;
    const g = createGroupState(room,signal.call_id,signal.payload.video === true,signal.sender_id,true); groupCall = g;
    showGroupCall(g,true); startRinging('incoming'); startGroupTimer(g); return;
  }
  const g = groupCall;
  if (!g || g.id !== signal.call_id || g.roomId !== signal.room_id || signal.sender_id === g.localId) return;
  if (g.voice && !g.members.some(m => m.id === signal.sender_id)) {
    const {data, error} = await client.rpc('voice_channel_roster', {p_room_id:g.roomId});
    if (error || groupCall !== g) return;
    mergeVoiceRoster(g, data || []);
  }
  if (!g.members.some(m => m.id === signal.sender_id)) return;
  const peerId = signal.sender_id;
  if (signal.kind === 'group_decline') {
    g.declined.add(peerId);
    if (g.initiator === g.localId && !g.peers.size && g.declined.size >= g.members.length - 1) { notify('Участники отклонили звонок или заняты.'); finishGroupCall(false); }
    return;
  }
  if (signal.kind === 'group_leave') {
    if (!g.joined && peerId === g.initiator) { notify('Групповой звонок завершён.'); finishGroupCall(false); }
    else removeGroupPeer(g,peerId);
    return;
  }
  if (!g.joined) return;
  if (signal.kind === 'group_join') {
    g.seenJoined = true; stopRinging(); clearTimeout(g.timer);
    await sendGroupSignal(g,peerId,'group_presence'); await maybeOfferGroupPeer(g,peerId); return;
  }
  if (signal.kind === 'group_presence') { g.seenJoined = true; stopRinging(); clearTimeout(g.timer); await maybeOfferGroupPeer(g,peerId); return; }
  if (signal.kind === 'group_ice') {
    const peer = g.peers.get(peerId);
    if (peer) { if (peer.pending.length < 100) peer.pending.push(signal.payload); await applyGroupIce(peer); }
    else { const list = g.pendingIce.get(peerId) || []; if (list.length < 100) list.push(signal.payload); g.pendingIce.set(peerId,list); }
    return;
  }
  if (signal.kind === 'group_offer') {
    if (peerId >= g.localId) return;
    const peer = makeGroupPeer(g,peerId); if (!peer || peer.pc.signalingState !== 'stable') return;
    await peer.pc.setRemoteDescription(signal.payload); await applyGroupIce(peer);
    const answer = await peer.pc.createAnswer(); await peer.pc.setLocalDescription(answer);
    if (groupCall === g && g.peers.get(peerId) === peer) await sendGroupSignal(g,peerId,'group_answer',peer.pc.localDescription.toJSON());
  }
  if (signal.kind === 'group_answer') {
    const peer = g.peers.get(peerId); if (!peer || peer.pc.signalingState !== 'have-local-offer') return;
    await peer.pc.setRemoteDescription(signal.payload); await applyGroupIce(peer);
  }
}
async function acceptGroupCall() {
  const g = groupCall; if (!g || !g.incoming || g.joined || g.accepting) return;
  g.accepting = true; stopRinging(); clearTimeout(g.timer); $('#group-call-accept').disabled = true;
  try { if (await prepareGroupMedia(g)) await broadcastGroup(g,'group_join'); }
  catch (error) { if (groupCall === g) { fail(error); finishGroupCall(true); } }
  finally { $('#group-call-accept').disabled = false; g.accepting = false; }
}
function finishGroupCall(tellPeers) {
  const g = groupCall; if (!g) return;
  stopRinging(); clearTimeout(g.timer);
  if (g.voice) {
    clearInterval(g.voiceHeartbeat);
    const notifyPeers = tellPeers && user && g.voiceSession ? broadcastGroup(g,'group_leave').catch(console.error) : Promise.resolve();
    if (g.voiceSession && client) notifyPeers.finally(() => client.rpc('leave_voice_channel',{p_room_id:g.roomId,p_session_id:g.voiceSession}).then(({error}) => { if (error) console.error(error); }).catch(console.error));
  } else if (tellPeers && user) {
    if (!g.joined && g.incoming) sendGroupSignal(g,g.initiator,'group_decline').catch(console.error);
    else broadcastGroup(g,'group_leave').catch(console.error);
  }
  groupCall = null;
  for (const peer of g.peers.values()) { peer.pc.onconnectionstatechange = null; peer.pc.onicecandidate = null; peer.pc.ontrack = null; peer.pc.close(); }
  g.stream?.getTracks().forEach(track => track.stop());
  $('#group-local-video').srcObject = null; $('#group-remote-media').replaceChildren();
  if ($('#group-call-dialog').open) $('#group-call-dialog').close(); syncCallDock(); syncSidebarCall(); if (g.voice) { voiceRosterCache.set(g.roomId,(g.voiceRoster || []).filter(m => m.id !== g.localId)); renderRooms(); }
}
$('#group-call-accept').addEventListener('click', acceptGroupCall);
$('#group-call-leave').addEventListener('click', () => finishGroupCall(true));
$('#group-call-toggle').addEventListener('click', () => setGroupMinimized(!$('#group-call-dialog').classList.contains('minimized')));
$('#group-call-dialog').addEventListener('cancel', e => { e.preventDefault(); finishGroupCall(true); });
$('#group-call-mute').addEventListener('click', () => {
  const track = groupCall?.stream?.getAudioTracks()[0]; if (!track) return;
  track.enabled = !track.enabled; $('#group-call-mute').textContent = track.enabled ? '🎙' : '🔇';
  $('#group-call-mute').title = track.enabled ? 'Выключить микрофон' : 'Включить микрофон';
  $('#group-call-mute').setAttribute('aria-label', $('#group-call-mute').title); syncSidebarCall();
});
// Краткая панель звонка доступна в списке чатов, полное окно остаётся поверх переписки.
function syncSidebarCall() {
  const group = Boolean(groupCall), direct = Boolean(call);
  $('#sidebar-call').classList.toggle('hidden', !group && !direct);
  if (!group && !direct) return;
  $('#sidebar-call-status').textContent = group ? $('#group-call-status').textContent : $('#call-status').textContent;
  $('#sidebar-call-name').textContent = group ? $('#group-call-name').textContent : $('#call-name').textContent;
  const track = (group ? groupCall.stream : call.stream)?.getAudioTracks?.()[0];
  const mute = $('#sidebar-call-mute'); mute.disabled = !track;
  mute.textContent = track && !track.enabled ? '🔇' : '🎙';
  mute.title = track && !track.enabled ? 'Включить микрофон' : 'Выключить микрофон';
  mute.setAttribute('aria-label', mute.title);
}
$('#sidebar-call-open').addEventListener('click', async () => {
  const roomId = groupCall?.roomId || call?.roomId;
  try {
    if (groupCall?.voice) { selectedCommunityId = communities.find(c => (c.voice_channels || []).includes(roomId))?.id || null; renderRooms(); $('#app').classList.remove('chat-open'); }
    else if (roomId && rooms.some(room => room.id === roomId)) await openRoom(roomId);
    if (groupCall) setGroupMinimized(false); else if (call) setCallMinimized(false);
  } catch (error) { fail(error); }
});
$('#sidebar-call-mute').addEventListener('click', () => { if (groupCall) $('#group-call-mute').click(); else if (call) $('#call-mute').click(); });
$('#sidebar-call-end').addEventListener('click', () => { if (groupCall) finishGroupCall(true); else if (call) finishCall(true); });
setRoomFilter('all');
init();
