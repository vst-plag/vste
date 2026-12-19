// Вставьте URL проекта и публичный anon (или publishable) ключ из Supabase.
const SUPABASE_URL = 'https://klvnmrslzxjikoistbio.supabase.co';
const SUPABASE_ANON_KEY = 'sb_publishable_BGvxljROPAMOQhYg6UJc5Q_bKKjc1g8';

const $ = (selector) => document.querySelector(selector);
const escapeHTML = (value = '') => String(value).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const initial = (name) => (name || '?').trim().charAt(0).toUpperCase();
const formatTime = (date) => {
  const d = new Date(date), now = new Date();
  return d.toDateString() === now.toDateString() ? d.toLocaleTimeString('ru-RU', {hour:'2-digit', minute:'2-digit'}) : d.toLocaleDateString('ru-RU', {day:'2-digit', month:'2-digit'});
};
let client, user, profile, rooms = [], activeRoom = null, filter = 'all', authMode = 'login', selectedUsers = [], realtime, refreshTimer, searchTimer, toastTimer, loadVersion = 0;
function notify(text) { const el = $('#toast'); el.textContent = text; el.classList.add('show'); clearTimeout(toastTimer); toastTimer = setTimeout(() => el.classList.remove('show'), 4000); }
function fail(error) { console.error(error); notify(error?.message || 'Что-то пошло не так. Попробуйте ещё раз.'); }
function setBusy(button, busy) { button.disabled = busy; }
function updatePresence() { const online = navigator.onLine; $('.profile small').innerHTML = `<i class="online-dot" style="background:${online ? '#64ce9d' : '#888'}"></i> ${online ? 'В сети' : 'Не в сети'}`; }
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
      else if (event === 'SIGNED_IN' && session && (!user || user.id !== session.user.id)) setTimeout(() => startSession(session.user).catch(fail), 0);
    });
  } catch (error) { showAuth(); fail(error); }
}
async function startSession(currentUser) {
  user = currentUser;
  const {data, error} = await client.from('profiles').select('*').eq('id', user.id).single();
  if (error) throw error;
  profile = data; $('#profile-name').textContent = profile.nickname; $('#profile-avatar').textContent = initial(profile.nickname);
  showApp(); updatePresence(); await loadRooms(); subscribe();
}
function resetSession() {
  if (realtime && client) client.removeChannel(realtime);
  realtime = null; user = null; profile = null; rooms = []; activeRoom = null; ++loadVersion;
  $('#app').classList.remove('chat-open'); $('#chat').classList.add('hidden'); $('#empty-state').classList.remove('hidden'); showAuth();
}
function subscribe() {
  if (realtime) client.removeChannel(realtime);
  realtime = client.channel('messenger-updates-' + user.id)
    .on('postgres_changes', {event:'INSERT', schema:'public', table:'messages'}, payload => {
      scheduleRefresh();
      if (activeRoom && payload.new.room_id === activeRoom.id) loadMessages(activeRoom.id).catch(fail);
    })
    .on('postgres_changes', {event:'INSERT', schema:'public', table:'room_members'}, () => scheduleRefresh())
    .subscribe(status => {
      if (status === 'SUBSCRIBED') { scheduleRefresh(); if (activeRoom) loadMessages(activeRoom.id).catch(fail); }
      $('#connection-label').textContent = status === 'SUBSCRIBED' ? 'Подключено' : status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' ? 'Нет подключения' : 'Подключение...';
      $('.connection-dot').style.background = status === 'SUBSCRIBED' ? '#64ce9d' : '#e3aa73';
    });
}
function scheduleRefresh() { clearTimeout(refreshTimer); refreshTimer = setTimeout(() => loadRooms().catch(fail), 250); }
async function loadRooms() {
  if (!user) return;
  const uid = user.id, version = ++loadVersion;
  const {data, error} = await client.from('rooms').select('id,name,type,created_by,created_at,room_members(user_id,profiles(id,nickname))').order('created_at', {ascending:false});
  if (error) throw error;
  const ids = data.map(r => r.id);
  // Последние сообщения загружаются отдельно: RLS ограничивает выборку доступными комнатами.
  const latest = await Promise.all(ids.map(async id => {
    const result = await client.from('messages').select('content,created_at,sender_id').eq('room_id', id).order('created_at', {ascending:false}).limit(1).maybeSingle();
    if (result.error) throw result.error;
    return result.data;
  }));
  if (!user || user.id !== uid || version !== loadVersion) return;
  rooms = data.map((r, i) => ({...r, last:latest[i], displayName:r.type === 'direct' ? (r.room_members.find(m => m.user_id !== uid)?.profiles?.nickname || 'Личный чат') : r.name}));
  rooms.sort((a,b) => new Date(b.last?.created_at || b.created_at) - new Date(a.last?.created_at || a.created_at));
  if (activeRoom) { activeRoom = rooms.find(r => r.id === activeRoom.id) || null; if (activeRoom) updateChatHeader(); }
  renderRooms();
}
function renderRooms() {
  const query = $('#search').value.trim().toLocaleLowerCase();
  const list = rooms.filter(r => (filter === 'all' || r.type === filter) && r.displayName.toLocaleLowerCase().includes(query));
  $('#room-count').textContent = rooms.length; $('#list-count').textContent = list.length;
  $('#room-list').innerHTML = list.length ? list.map(r => `<button class="room-row ${activeRoom?.id === r.id ? 'active' : ''}" data-id="${r.id}"><span class="avatar ${r.type}">${r.type === 'channel' ? '♬' : escapeHTML(initial(r.displayName))}</span><span class="room-copy"><span class="room-top"><strong>${escapeHTML(r.displayName)}</strong><time>${r.last ? formatTime(r.last.created_at) : ''}</time></span><span class="room-preview">${escapeHTML(r.last?.content || 'Пока нет сообщений')}</span></span></button>`).join('') : '<div class="list-empty">Здесь пока ничего нет.<br>Начните новый разговор ✨</div>';
}
function updateChatHeader() {
  if (!activeRoom) return;
  $('#chat-title').textContent = activeRoom.displayName;
  const count = activeRoom.room_members.length;
  const kind = {direct:'Личный чат',group:'Группа',channel:'Канал'}[activeRoom.type];
  $('#chat-subtitle').textContent = `${kind} · участников: ${count}`;
  $('#chat-avatar').textContent = activeRoom.type === 'channel' ? '♬' : initial(activeRoom.displayName);
  $('#chat-avatar').className = `avatar ${activeRoom.type}`;
  const canWrite = activeRoom.type !== 'channel' || activeRoom.created_by === user.id;
  $('#message-form').classList.toggle('hidden', !canWrite); $('#channel-notice').classList.toggle('hidden', canWrite);
}
async function openRoom(id) {
  activeRoom = rooms.find(r => r.id === id); if (!activeRoom) return;
  updateChatHeader(); renderRooms(); $('#empty-state').classList.add('hidden'); $('#chat').classList.remove('hidden'); $('#app').classList.add('chat-open');
  $('#messages').innerHTML = '<div class="list-empty">Загрузка сообщений...</div>';
  await loadMessages(id);
}
async function loadMessages(roomId) {
  const {data, error} = await client.from('messages').select('id,content,sender_id,created_at,profiles(nickname)').eq('room_id', roomId).order('created_at', {ascending:true});
  if (error) throw error;
  if (!activeRoom || activeRoom.id !== roomId) return;
  const container = $('#messages');
  const nearBottom = container.scrollHeight - container.scrollTop - container.clientHeight < 120;
  container.innerHTML = data.length ? data.map(m => `<div class="message ${m.sender_id === user.id ? 'mine' : ''}">${m.sender_id !== user.id ? `<div class="message-meta">${escapeHTML(m.profiles?.nickname || 'Пользователь')}</div>` : ''}<div class="bubble">${escapeHTML(m.content)}</div><time>${formatTime(m.created_at)}</time></div>`).join('') : '<div class="list-empty">Пока тихо. Начните разговор первым!</div>';
  if (nearBottom) container.scrollTop = container.scrollHeight;
}
async function findUsers() {
  const query = $('#user-search').value.trim();
  if (!query) { $('#user-results').innerHTML = ''; return; }
  // Спецсимволы LIKE экранируются, чтобы поиск оставался буквальным.
  const safe = query.replace(/[\\%_]/g, '\\$&');
  const {data, error} = await client.from('profiles').select('id,nickname').neq('id', user.id).ilike('nickname', `%${safe}%`).limit(20);
  if (error) throw error;
  if ($('#user-search').value.trim() !== query) return;
  const available = data.filter(p => !selectedUsers.some(s => s.id === p.id));
  $('#user-results').innerHTML = available.length ? available.map(p => `<button type="button" class="user-option" data-id="${p.id}" data-name="${escapeHTML(p.nickname)}"><span class="avatar">${escapeHTML(initial(p.nickname))}</span>${escapeHTML(p.nickname)}</button>`).join('') : '<div class="list-empty">Пользователи не найдены</div>';
}
function renderSelected() { $('#selected-users').innerHTML = selectedUsers.map(p => `<button type="button" class="selected-chip" data-id="${p.id}">${escapeHTML(p.nickname)} ×</button>`).join(''); }
function openDialog() { selectedUsers = []; renderSelected(); $('#room-form').reset(); $('#user-results').innerHTML = ''; updateRoomType(); $('#room-dialog').showModal(); }
function updateRoomType() { const direct = $('#room-type').value === 'direct'; $('#room-name-label').classList.toggle('hidden', direct); $('#room-name').required = !direct; $('#modal-hint').textContent = direct ? 'Выберите одного собеседника. Пользователи должны предварительно зарегистрироваться.' : 'Выберите участников из зарегистрированных пользователей. Добавить их можно при создании.'; if (direct && selectedUsers.length > 1) selectedUsers = selectedUsers.slice(0,1); renderSelected(); }

document.querySelectorAll('[data-auth]').forEach(button => button.addEventListener('click', () => {
  authMode = button.dataset.auth; document.querySelectorAll('[data-auth]').forEach(b => b.classList.toggle('active', b === button));
  $('#nickname-label').classList.toggle('hidden', authMode !== 'signup'); $('#nickname').required = authMode === 'signup'; $('#auth-submit').innerHTML = authMode === 'signup' ? 'Создать аккаунт <span>→</span>' : 'Войти <span>→</span>';
}));
$('#auth-form').addEventListener('submit', async e => {
  e.preventDefault(); if (!client) return notify('Сначала укажите ключи Supabase в app.js');
  const button = $('#auth-submit'); setBusy(button, true);
  try {
    const email = $('#email').value.trim(), password = $('#password').value;
    if (authMode === 'signup') {
      const nickname = $('#nickname').value.trim(); if (nickname.length < 2) throw new Error('Никнейм должен содержать не менее 2 символов');
      const {data, error} = await client.auth.signUp({email, password, options:{data:{nickname}}}); if (error) throw error;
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
  e.preventDefault(); const button = e.submitter; setBusy(button, true);
  try { const {data, error} = await client.rpc('create_room', {p_type:$('#room-type').value,p_name:$('#room-name').value.trim(),p_members:selectedUsers.map(p => p.id)}); if (error) throw error; $('#room-dialog').close(); await loadRooms(); await openRoom(data); } catch (error) { fail(error); } finally { setBusy(button, false); }
});
$('#room-list').addEventListener('click', e => { const button = e.target.closest('[data-id]'); if (button) openRoom(button.dataset.id).catch(fail); });
$('#filters').addEventListener('click', e => { const button = e.target.closest('[data-filter]'); if (!button) return; filter = button.dataset.filter; document.querySelectorAll('[data-filter]').forEach(b => b.classList.toggle('active', b === button)); renderRooms(); });
$('#search').addEventListener('input', renderRooms);
$('#back').addEventListener('click', () => $('#app').classList.remove('chat-open'));
$('#message-form').addEventListener('submit', async e => {
  e.preventDefault(); const input = $('#message-input'), content = input.value.trim(), roomId = activeRoom?.id; if (!content || !roomId) return;
  const button = e.submitter; setBusy(button, true);
  try { const {error} = await client.from('messages').insert({room_id:roomId,sender_id:user.id,content}); if (error) throw error; if (input.value.trim() === content) input.value = ''; await Promise.all([loadMessages(roomId), loadRooms()]); $('#messages').scrollTop = $('#messages').scrollHeight; } catch (error) { fail(error); } finally { setBusy(button, false); input.focus(); }
});
document.addEventListener('keydown', e => { if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); $('#search').focus(); } });
init();
