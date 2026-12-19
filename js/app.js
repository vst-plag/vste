/* ============================================================
   Vibe — интерактивный демо-интерфейс чата (vanilla JS)
   Отправка сообщений, переключение диалогов, реакции,
   ответы, вложения, поиск, эмодзи, имитация «печатает…».
   ============================================================ */
(() => {
  'use strict';

  const $ = (sel, root = document) => root.querySelector(sel);
  const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

  /* ---------------- Утилиты ---------------- */
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]
  ));

  const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

  const hashStr = (s) => {
    let h = 0;
    for (const ch of String(s)) h = (h * 31 + ch.charCodeAt(0)) | 0;
    return Math.abs(h);
  };

  const GRADS = [
    ['#7C5CFF', '#4F8CFF'], ['#FF6B9D', '#FF9F6B'], ['#2DD4BF', '#3B82F6'],
    ['#F472B6', '#A855F7'], ['#34D399', '#10B981'], ['#FBBF24', '#F97316'],
    ['#F87171', '#FB923C'], ['#818CF8', '#22D3EE'],
  ];
  const gradOf = (id) => GRADS[hashStr(id) % GRADS.length];

  const initialsOf = (name) => {
    const parts = String(name).trim().split(/\s+/);
    return ((parts[0]?.[0] || '') + (parts[1]?.[0] || '')).toUpperCase();
  };

  const nowTime = () => new Date().toLocaleTimeString('ru-RU', { hour: '2-digit', minute: '2-digit' });

  // Детерминированный «шум» для волновой формы голосовых
  const seeded = (n) => {
    const x = Math.sin(n * 127.1 + 311.7) * 43758.5453;
    return x - Math.floor(x);
  };

  /* ---------------- Эмодзи ---------------- */
  const EMOJIS = [
    '😀', '😃', '😄', '😁', '😅', '😂', '🙂', '😉',
    '😊', '😍', '😎', '🤩', '🤔', '🙃', '😴', '🥳',
    '👍', '👎', '👌', '🙏', '👏', '💪', '🤝', '👀',
    '🔥', '⚡', '✨', '🎉', '❤️', '💜', '💙', '💚',
    '💯', '✅', '❌', '🚀', '⭐', '🌟', '💡', '🎯',
    '📌', '📸', '🎙️', '☕', '🌈', '🍕', '🍀', '🌙',
  ];
  const QUICK_REACTIONS = ['👍', '❤️', '😂', '😮', '😢', '🔥', '🙏', '🎉'];

  /* ---------------- Вложения ---------------- */
  // Абстрактный «референс» — инлайновый SVG, чтобы демо работало офлайн
  const REF_IMAGE = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(`
    <svg xmlns="http://www.w3.org/2000/svg" width="640" height="400" viewBox="0 0 640 400">
      <defs>
        <linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stop-color="#7C5CFF"/>
          <stop offset=".55" stop-color="#4F8CFF"/>
          <stop offset="1" stop-color="#22D3EE"/>
        </linearGradient>
        <linearGradient id="sun" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="#FFE9A8"/>
          <stop offset="1" stop-color="#FF9F6B"/>
        </linearGradient>
      </defs>
      <rect width="640" height="400" fill="url(#g)"/>
      <circle cx="500" cy="110" r="58" fill="url(#sun)" opacity=".95"/>
      <path d="M0 300 Q140 230 300 285 T640 250 V400 H0 Z" fill="#121316" opacity=".5"/>
      <path d="M0 345 Q200 290 400 335 T640 315 V400 H0 Z" fill="#121316" opacity=".72"/>
      <path d="M0 380 Q160 350 340 372 T640 360 V400 H0 Z" fill="#0C0D10" opacity=".9"/>
      <g fill="#fff" opacity=".85">
        <circle cx="90" cy="70" r="2.5"/><circle cx="180" cy="120" r="1.8"/>
        <circle cx="300" cy="60" r="2.2"/><circle cx="420" cy="45" r="1.6"/>
        <circle cx="580" cy="200" r="2"/><circle cx="60" cy="180" r="1.5"/>
      </g>
    </svg>`);

  /* ---------------- Демо-данные ---------------- */
  let seq = 1000;
  const uid = () => ++seq;

  const chats = [
    {
      id: 'c1',
      name: 'Алексей Морозов',
      type: 'personal',
      status: 'online',
      statusText: 'в сети',
      unread: 2,
      typing: false,
      messages: [
        { id: 1, from: 'them', text: 'Привет! Как продвигается работа над макетом?', time: '12:30' },
        {
          id: 2, from: 'me', time: '12:32',
          text: 'Привет! Почти готово — дорабатываю мобильные версии и состояния компонентов',
          reply: { id: 1, name: 'Алексей Морозов', text: 'Привет! Как продвигается работа над макетом?' },
        },
        {
          id: 3, from: 'them', time: '12:35',
          image: REF_IMAGE,
          text: 'Вот референс по матовому стеклу, который я нашёл — смотри на свечение по краям',
          reactions: [
            { emoji: '🔥', count: 2, mine: false },
            { emoji: '👍', count: 1, mine: true },
          ],
        },
        { id: 4, from: 'them', time: '12:36', voice: 14 },
        {
          id: 5, from: 'me', time: '12:40', read: true,
          text: 'Отлично, беру в работу! Скину результат к вечеру 🙌',
        },
        {
          id: 6, from: 'them', time: '12:45',
          text: 'Созвон в 15:00 удобно? Обсудим детали перед демо',
          reactions: [{ emoji: '👌', count: 1, mine: false }],
        },
      ],
      replies: [
        'Хорошо, договорились!',
        'Сейчас посмотрю и напишу.',
        'Принято, до связи 👋',
        'Отлично, тогда жду к вечеру.',
      ],
      replyAuthors: null,
    },
    {
      id: 'c2',
      name: 'Мария Соколова',
      type: 'personal',
      status: 'away',
      statusText: 'была недавно',
      unread: 0,
      typing: true,
      messages: [
        { id: 11, from: 'them', time: '09:12', text: 'Доброе утро! ☀️ Не забудь про встречу в 11:00' },
        {
          id: 12, from: 'me', time: '09:15', read: true,
          text: 'Доброе! Буду, подготовил материалы к обсуждению',
          reactions: [{ emoji: '👍', count: 2, mine: false }],
        },
        { id: 13, from: 'them', time: '09:16', text: 'Отлично, тогда увидимся 😊' },
      ],
      replies: [
        'Хорошо, спасибо!',
        'Да, буду на связи.',
        'Ок, посмотрю чуть позже 🙂',
        'Согласна, давай так и сделаем.',
      ],
      replyAuthors: null,
    },
    {
      id: 'c3',
      name: 'Команда дизайна',
      type: 'group',
      members: '14 участников • 6 в сети',
      unread: 5,
      typing: false,
      messages: [
        {
          id: 21, from: 'them', author: 'Ирина Волкова', authorColor: '#FF6B9D', time: '11:02',
          text: 'Ребят, обновила гайдлайн по компонентам — теперь радиусы и тени единые',
        },
        {
          id: 22, from: 'them', author: 'Дмитрий Ким', authorColor: '#2DD4BF', time: '11:05',
          text: 'Круто! Пойдём правки в библиотеку компонентов?',
        },
        {
          id: 23, from: 'me', time: '11:07',
          text: 'Да, беру кнопки и инпуты, остальное на вас — успеем до пятницы',
          reactions: [
            { emoji: '👍', count: 3, mine: false },
            { emoji: '🎉', count: 1, mine: true },
          ],
        },
        {
          id: 24, from: 'them', author: 'Ирина Волкова', authorColor: '#FF6B9D', time: '11:09',
          image: REF_IMAGE,
          text: 'И вот так выглядит новая главная в тёмной теме',
          reactions: [{ emoji: '😍', count: 4, mine: false }],
        },
        { id: 25, from: 'them', author: 'Дмитрий Ким', authorColor: '#2DD4BF', time: '11:11', voice: 9 },
      ],
      replies: [
        'Принято!',
        'Кто-нибудь успеет посмотреть до пятницы?',
        'Хорошая идея, +1 👍',
        'Сейчас скину ссылку на макет.',
      ],
      replyAuthors: [
        { name: 'Ирина Волкова', color: '#FF6B9D' },
        { name: 'Дмитрий Ким', color: '#2DD4BF' },
      ],
    },
    {
      id: 'c4',
      name: 'Новости продукта',
      type: 'group',
      members: '2 431 участник',
      unread: 0,
      typing: false,
      messages: [
        {
          id: 31, from: 'them', author: 'Команда Vibe', authorColor: '#7C5CFF', time: '08:30',
          text: '🚀 Релиз 2.4: тёмная тема, реакции на сообщения и быстрый поиск по чатам',
          reactions: [
            { emoji: '❤️', count: 5, mine: false },
            { emoji: '🚀', count: 8, mine: false },
          ],
        },
        {
          id: 32, from: 'me', time: '08:41', read: true,
          text: 'Уже обновился, выглядит отлично! Особенно стекло в сайдбаре 🔥',
          reactions: [{ emoji: '🔥', count: 2, mine: false }],
        },
        {
          id: 33, from: 'them', author: 'Команда Vibe', authorColor: '#7C5CFF', time: '08:45',
          text: 'Рады, что нравится! Дальше — голосовые звонки и реакции-стикеры 📣',
        },
      ],
      replies: [
        'Спасибо за фидбэк!',
        'Скоро расскажем подробности.',
        'Следите за обновлениями 📌',
      ],
      replyAuthors: [{ name: 'Команда Vibe', color: '#7C5CFF' }],
    },
  ];

  /* ---------------- Состояние ---------------- */
  const state = {
    activeId: 'c1',
    tab: 'all',
    listQuery: '',
    reply: null,          // { id, name, text }
    pendingImage: null,   // { src, name }
    chatSearch: { open: false, q: '' },
  };

  const getActive = () => chats.find((c) => c.id === state.activeId);
  const chatById = (id) => chats.find((c) => c.id === id);

  /* ---------------- DOM ---------------- */
  const app = $('#app');
  const chatListEl = $('#chatList');
  const listEmptyEl = $('#listEmpty');
  const messagesEl = $('#messages');
  const headInfoEl = $('#chatHeadInfo');
  const input = $('#msgInput');
  const sendBtn = $('#sendBtn');
  const replyBar = $('#replyBar');
  const attachChip = $('#attachChip');
  const emojiPanel = $('#emojiPanel');
  const emojiPop = $('#emojiPop');
  const fileInput = $('#fileInput');

  /* ---------------- Иконки (для генерации разметки) ---------------- */
  const ICO = {
    reply: '<svg class="ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M9 10L4 15l5 5"/><path d="M20 4v7a4 4 0 0 1-4 4H4"/></svg>',
    react: '<svg class="ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><circle cx="12" cy="12" r="9"/><path d="M8.5 14.2s1.4 1.9 3.5 1.9 3.5-1.9 3.5-1.9"/><circle cx="9" cy="10" r="1.1" fill="currentColor" stroke="none"/><circle cx="15" cy="10" r="1.1" fill="currentColor" stroke="none"/><path d="M19 4v4M17 6h4" stroke-width="1.6"/></svg>',
    play: '<svg class="ico icon-play" viewBox="0 0 24 24" fill="currentColor"><path d="M8 5.5v13a1 1 0 0 0 1.5.87l10-6.5a1 1 0 0 0 0-1.74l-10-6.5A1 1 0 0 0 8 5.5z"/></svg>',
    pause: '<svg class="ico icon-pause" viewBox="0 0 24 24" fill="currentColor"><rect x="6.5" y="5" width="4" height="14" rx="1.4"/><rect x="13.5" y="5" width="4" height="14" rx="1.4"/></svg>',
    check: '<svg class="ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M2 13l4 4L14 7"/><path d="M11 15l2 2 9-11"/></svg>',
    dots: '<svg class="ico" viewBox="0 0 24 24" fill="currentColor"><circle cx="5" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="19" cy="12" r="1.8"/></svg>',
  };

  /* ---------------- Список чатов ---------------- */
  const previewOf = (chat) => {
    const m = chat.messages[chat.messages.length - 1];
    if (!m) return 'Нет сообщений';
    let text;
    if (m.image) text = '📷 Фото';
    else if (m.voice) text = '🎙 Голосовое сообщение';
    else text = m.text || '';
    const prefix = m.from === 'me' ? 'Вы: ' : (m.author ? m.author.split(' ')[0] + ': ' : '');
    return prefix + text;
  };

  function renderChatList(intro = false) {
    clearTimeout(renderChatList._introT);
    chatListEl.classList.toggle('intro', intro);
    if (intro) {
      renderChatList._introT = setTimeout(() => chatListEl.classList.remove('intro'), 900);
    }

    const q = state.listQuery.trim().toLowerCase();
    const filtered = chats.filter((c) => {
      const tabOk = state.tab === 'all' || c.type === state.tab;
      const qOk = !q || c.name.toLowerCase().includes(q) || previewOf(c).toLowerCase().includes(q);
      return tabOk && qOk;
    });

    listEmptyEl.hidden = filtered.length > 0;
    chatListEl.innerHTML = filtered.map((c, i) => {
      const [g1, g2] = gradOf(c.id);
      const last = c.messages[c.messages.length - 1];
      const dotClass = c.type === 'personal' ? (c.status === 'online' ? 'dot dot-online' : 'dot dot-away') : '';
      const time = last ? last.time : '';
      const isActive = c.id === state.activeId;

      const preview = c.typing
        ? '<span class="ci-typing">печатает…</span>'
        : `<span class="ci-preview">${esc(previewOf(c))}</span>`;

      const badge = c.unread > 0 && !isActive
        ? `<span class="badge">${c.unread > 99 ? '99+' : c.unread}</span>`
        : '';

      return `
        <button class="chat-item ${isActive ? 'active' : ''}" data-id="${c.id}" role="listitem" style="--i:${i}">
          <span class="avatar" style="--g1:${g1};--g2:${g2}">
            ${esc(initialsOf(c.name))}
            ${dotClass ? `<i class="${dotClass}"></i>` : ''}
          </span>
          <span class="ci-body">
            <span class="ci-top">
              <span class="ci-name">${esc(c.name)}</span>
              <span class="ci-time">${esc(time)}</span>
            </span>
            <span class="ci-bottom">${preview}${badge}</span>
          </span>
        </button>`;
    }).join('');
  }

  /* ---------------- Шапка чата ---------------- */
  function renderHeader() {
    const chat = getActive();
    const [g1, g2] = gradOf(chat.id);

    let statusHTML;
    if (chat.typing) {
      statusHTML = `<span class="typing">печатает<span class="typing-dots"><i></i><i></i><i></i></span></span>`;
    } else if (chat.type === 'group') {
      statusHTML = `<span>${esc(chat.members)}</span>`;
    } else {
      const cls = chat.status === 'online' ? 'online-txt' : '';
      statusHTML = `<span class="${cls}">${esc(chat.statusText)}</span>`;
    }

    headInfoEl.innerHTML = `
      <span class="avatar" style="--g1:${g1};--g2:${g2}">${esc(initialsOf(chat.name))}</span>
      <span class="chi-text">
        <span class="chi-name">${esc(chat.name)}</span>
        <span class="chi-status">${statusHTML}</span>
      </span>`;
  }

  /* ---------------- Лента сообщений ---------------- */
  function voiceHTML(m) {
    const bars = Array.from({ length: 34 }, (_, i) => {
      const h = 22 + seeded(i * 7.13 + m.id) * 74;
      return `<i style="height:${h.toFixed(0)}%"></i>`;
    }).join('');
    const dur = m.voice;
    const label = `0:${String(dur).padStart(2, '0')}`;
    return `
      <div class="voice" data-dur="${dur}" style="--dur:${dur}s">
        <button class="voice-play" aria-label="Воспроизвести голосовое сообщение">${ICO.play}${ICO.pause}</button>
        <div class="voice-main">
          <div class="voice-wave">${bars}<span class="voice-fill"></span></div>
          <div class="voice-meta"><span class="voice-time">${label}</span><span>${label}</span></div>
        </div>
      </div>`;
  }

  function messageHTML(m, prev, opts, idx = 0) {
    const chat = getActive();
    const me = m.from === 'me';
    const sameAuthor = prev && prev.from === m.from && prev.author === m.author;
    const tight = sameAuthor ? 'tight' : 'first';
    const isNew = opts.newId === m.id;

    let body = '';

    if (m.reply) {
      body += `
        <div class="msg-reply" data-goto="${m.reply.id}" role="button" tabindex="0">
          <span class="msg-reply-name">${esc(m.reply.name)}</span>
          <span class="msg-reply-text">${esc(m.reply.text)}</span>
        </div>`;
    }
    if (m.image) {
      body += `<img class="msg-image" src="${m.image}" alt="Вложение: изображение" loading="lazy">`;
    }
    if (m.voice) body += voiceHTML(m);

    let text = m.text || '';
    if (state.chatSearch.q && text) {
      const q = state.chatSearch.q.trim();
      if (q) {
        const re = new RegExp(`(${escapeRe(esc(q))})`, 'gi');
        text = esc(text).replace(re, '<mark>$1</mark>');
      }
    } else {
      text = esc(text);
    }
    if (text) body += `<div class="msg-text">${text}</div>`;

    let reactions = '';
    if (m.reactions && m.reactions.length) {
      reactions = m.reactions.map((r) => `
        <button class="reaction ${r.mine ? 'mine' : ''} ${opts.popMsgId === m.id && opts.popEmoji === r.emoji ? 'pop' : ''}"
                data-emoji="${r.emoji}" aria-label="Реакция ${r.emoji}">
          ${r.emoji}<span>${r.count}</span>
        </button>`).join('');
    }
    const addReaction = `
      <button class="reaction reaction-add" data-act="react" aria-label="Добавить реакцию" title="Добавить реакцию">
        <span style="font-size:14px;line-height:1">＋</span>
      </button>`;
    const reactionsHTML = `<div class="msg-reactions">${reactions}${addReaction}</div>`;

    const authorColor = m.author && m.authorColor ? m.authorColor : '';
    const showName = !me && m.author && (!sameAuthor || (prev && prev.author !== m.author));

    const avatar = me ? '' : `
      <span class="msg-avatar ${sameAuthor ? 'hidden' : ''}"
            style="--g1:${gradOf(m.author || chat.id)[0]};--g2:${gradOf(m.author || chat.id)[1]}">
        ${esc(m.author ? initialsOf(m.author) : initialsOf(chat.name))}
      </span>`;

    const meta = `
      <div class="msg-meta">
        <span>${esc(m.time)}</span>
        ${me && m.read ? `<span class="read" title="Прочитано">${ICO.check}</span>` : ''}
      </div>`;

    const actions = `
      <div class="msg-actions">
        <button data-act="reply" aria-label="Ответить" title="Ответить">${ICO.reply}</button>
        <button data-act="react" aria-label="Реакция" title="Реакция">${ICO.react}</button>
        <button data-act="more" aria-label="Ещё" title="Ещё">${ICO.dots}</button>
      </div>`;

    return `
      <div class="msg ${me ? 'msg-me' : 'msg-them'} ${tight} ${isNew ? 'msg-new' : ''}"
           data-id="${m.id}" tabindex="-1" style="--i:${idx}">
        ${avatar}
        <div class="msg-col">
          ${showName ? `<span class="msg-author" style="color:${authorColor}">${esc(m.author)}</span>` : ''}
          <div class="msg-bubble">${body}${reactionsHTML}</div>
          ${meta}
          ${actions}
        </div>
      </div>`;
  }

  function renderMessages(opts = {}) {
    stopVoice(); // любая перерисовка останавливает демо-воспроизведение
    const chat = getActive();
    const q = state.chatSearch.q.trim();
    const list = q
      ? chat.messages.filter((m) =>
          (m.text || '').toLowerCase().includes(q.toLowerCase()) ||
          (m.author || '').toLowerCase().includes(q.toLowerCase()))
      : chat.messages;

    // счётчик найденного
    if (state.chatSearch.open) {
      $('#msgSearchCount').textContent = q ? `Найдено: ${list.length}` : '';
    }

    // класс «входа» — каскадное появление ленты только при открытии чата
    clearTimeout(renderMessages._introT);
    if (opts.intro) {
      messagesEl.classList.add('intro');
      renderMessages._introT = setTimeout(() => messagesEl.classList.remove('intro'), 900);
    } else {
      messagesEl.classList.remove('intro');
    }

    if (!list.length) {
      messagesEl.innerHTML = `
        <div class="day-sep">Сегодня</div>
        <div class="msg-search-empty">${q ? 'Ничего не найдено по запросу «' + esc(q) + '»' : 'Сообщений пока нет'}</div>`;
      return;
    }

    const html = list.map((m, i) => messageHTML(m, list[i - 1], opts, i)).join('');
    messagesEl.innerHTML = `<div class="day-sep">Сегодня</div>${html}`;
  }

  /* ---------------- Прокрутка ---------------- */
  const scrollToBottom = (smooth = true) => {
    messagesEl.scrollTo({ top: messagesEl.scrollHeight, behavior: smooth ? 'smooth' : 'auto' });
  };

  /* ---------------- Композер: ответ и вложение ---------------- */
  function renderComposerState() {
    if (state.reply) {
      replyBar.hidden = false;
      $('#replyBarName').textContent = 'Ответ для ' + state.reply.name;
      $('#replyBarText').textContent = state.reply.text || 'Сообщение';
    } else {
      replyBar.hidden = true;
    }

    if (state.pendingImage) {
      attachChip.hidden = false;
      $('#attachThumb').src = state.pendingImage.src;
      $('#attachName').textContent = state.pendingImage.name;
    } else {
      attachChip.hidden = true;
    }
  }

  const hasDraft = () => input.value.trim().length > 0 || !!state.pendingImage;
  const updateSendState = () => { sendBtn.disabled = !hasDraft(); };

  /* ---------------- Отрисовка всего ---------------- */
  function renderAll() {
    renderChatList(true);
    renderHeader();
    renderMessages({ intro: true });
    renderComposerState();
  }

  /* ---------------- Тосты ---------------- */
  function toast(text) {
    const el = document.createElement('div');
    el.className = 'toast';
    el.textContent = text;
    $('#toastWrap').appendChild(el);
    setTimeout(() => el.remove(), 2900);
  }

  /* ---------------- Отправка сообщения ---------------- */
  function sendMessage() {
    const text = input.value.trim();
    if (!text && !state.pendingImage) return;

    const chat = getActive();
    const msg = {
      id: uid(),
      from: 'me',
      time: nowTime(),
      text,
      reply: state.reply ? { ...state.reply } : null,
    };
    if (state.pendingImage) {
      msg.image = state.pendingImage.src;
      if (!msg.text) msg.text = '';
    }
    chat.messages.push(msg);

    // сброс черновика
    input.value = '';
    input.style.height = 'auto';
    state.reply = null;
    state.pendingImage = null;
    updateSendState();
    renderComposerState();

    // анимация кнопки отправки
    sendBtn.classList.remove('fly');
    void sendBtn.offsetWidth;
    sendBtn.classList.add('fly');

    renderChatList();
    renderMessages({ newId: msg.id });
    scrollToBottom();

    scheduleReply(chat);
  }

  /* ---------------- Имитация ответа собеседника ---------------- */
  function scheduleReply(chat) {
    clearTimeout(chat._t1);
    clearTimeout(chat._t2);

    chat._t1 = setTimeout(() => {
      chat.typing = true;
      if (state.activeId === chat.id) renderHeader();
      renderChatList();
    }, 700);

    chat._t2 = setTimeout(() => {
      chat.typing = false;
      const text = chat.replies[hashStr(String(chat.messages.length)) % chat.replies.length];
      const reply = { id: uid(), from: 'them', time: nowTime(), text };
      if (chat.replyAuthors && chat.replyAuthors.length) {
        const a = chat.replyAuthors[hashStr(text) % chat.replyAuthors.length];
        reply.author = a.name;
        reply.authorColor = a.color;
      }
      chat.messages.push(reply);

      if (state.activeId === chat.id) {
        renderMessages({ newId: reply.id });
        renderHeader();
        scrollToBottom();
      } else {
        chat.unread += 1;
      }
      renderChatList();
    }, 2600);
  }

  /* ---------------- Переключение чата ---------------- */
  function openChat(id) {
    if (state.activeId !== id) {
      // «заглушка» для поиска по чату
      closeChatSearch(true);
      state.reply = null;
      input.value = '';
      input.style.height = 'auto';
      updateSendState();
    }
    state.activeId = id;
    const chat = getActive();
    chat.unread = 0;
    app.dataset.view = 'chat';
    renderAll();
    scrollToBottom(false);
    input.focus({ preventScroll: true });
  }

  /* ---------------- Поиск по чату ---------------- */
  function openChatSearch() {
    state.chatSearch.open = true;
    $('#chatSearchBar').hidden = false;
    $('#msgSearch').focus();
  }

  function closeChatSearch(silent) {
    state.chatSearch.open = false;
    state.chatSearch.q = '';
    $('#chatSearchBar').hidden = true;
    $('#msgSearch').value = '';
    if (!silent) renderMessages();
  }

  /* ---------------- Реакции ---------------- */
  function toggleReaction(msgId, emoji) {
    const chat = getActive();
    const m = chat.messages.find((x) => x.id === msgId);
    if (!m) return;
    m.reactions = m.reactions || [];

    const r = m.reactions.find((x) => x.emoji === emoji);
    if (r) {
      r.mine = !r.mine;
      r.count += r.mine ? 1 : -1;
      if (r.count <= 0) m.reactions = m.reactions.filter((x) => x !== r);
    } else {
      m.reactions.push({ emoji, count: 1, mine: true });
    }
    renderMessages({ popMsgId: msgId, popEmoji: emoji });
  }

  /* ---------------- Поповер реакций ---------------- */
  let popTargetMsgId = null;

  function openEmojiPop(anchorEl, msgId) {
    popTargetMsgId = msgId;
    emojiPop.innerHTML = QUICK_REACTIONS.map((e) => `<button data-emoji="${e}" aria-label="Реакция ${e}">${e}</button>`).join('');
    emojiPop.hidden = false;

    const rect = anchorEl.getBoundingClientRect();
    emojiPop.style.visibility = 'hidden';
    emojiPop.style.left = '0px';
    emojiPop.style.top = '0px';
    // после расчёта размеров — позиционируем
    requestAnimationFrame(() => {
      const pr = emojiPop.getBoundingClientRect();
      let left = rect.left + rect.width / 2 - pr.width / 2;
      let top = rect.top - pr.height - 10;
      left = Math.max(8, Math.min(left, window.innerWidth - pr.width - 8));
      if (top < 8) top = rect.bottom + 10; // если не влезает сверху — снизу
      emojiPop.style.left = `${left}px`;
      emojiPop.style.top = `${top}px`;
      emojiPop.style.visibility = 'visible';
    });
  }

  function closeEmojiPop() {
    emojiPop.hidden = true;
    popTargetMsgId = null;
  }

  /* ---------------- Панель эмодзи в композере ---------------- */
  let emojiPanelBuilt = false;
  function toggleEmojiPanel() {
    if (emojiPanel.hidden) {
      if (!emojiPanelBuilt) {
        emojiPanel.innerHTML = EMOJIS.map((e) => `<button type="button" data-emoji="${e}" aria-label="Вставить ${e}">${e}</button>`).join('');
        emojiPanelBuilt = true;
      }
      emojiPanel.hidden = false;
    } else {
      emojiPanel.hidden = true;
    }
  }

  function insertEmoji(emoji) {
    const el = input;
    const s = el.selectionStart;
    const e = el.selectionEnd;
    el.value = el.value.slice(0, s) + emoji + el.value.slice(e);
    const pos = s + emoji.length;
    el.selectionStart = el.selectionEnd = pos;
    el.focus();
    autoGrow();
    updateSendState();
  }

  /* ---------------- Авто-рост поля ---------------- */
  function autoGrow() {
    input.style.height = 'auto';
    input.style.height = Math.min(input.scrollHeight, 132) + 'px';
  }

  /* ---------------- Голосовые (демо-воспроизведение) ---------------- */
  let voiceTimer = null;
  let playingVoice = null;

  function stopVoice() {
    if (playingVoice) {
      playingVoice.classList.remove('playing');
      const dur = playingVoice.dataset.dur;
      const t = playingVoice.querySelector('.voice-time');
      if (t) t.textContent = `0:${String(dur).padStart(2, '0')}`;
      playingVoice = null;
    }
    if (voiceTimer) {
      clearInterval(voiceTimer);
      voiceTimer = null;
    }
  }

  function toggleVoice(el) {
    const isPlaying = el.classList.contains('playing');
    stopVoice();
    if (isPlaying) return;

    el.classList.add('playing');
    playingVoice = el;
    const dur = Number(el.dataset.dur) || 10;
    const timeEl = el.querySelector('.voice-time');
    let cur = 0;
    if (timeEl) timeEl.textContent = '0:00';
    voiceTimer = setInterval(() => {
      cur += 1;
      if (cur > dur) {
        stopVoice();
        return;
      }
      if (timeEl) timeEl.textContent = `0:${String(cur).padStart(2, '0')}`;
    }, 1000);
  }

  /* ---------------- События ---------------- */

  // Список чатов
  chatListEl.addEventListener('click', (e) => {
    const item = e.target.closest('.chat-item');
    if (item) openChat(item.dataset.id);
  });

  // Поиск по чатам + вкладки
  $('#chatSearch').addEventListener('input', (e) => {
    state.listQuery = e.target.value;
    renderChatList();
  });

  $('#tabs').addEventListener('click', (e) => {
    const tab = e.target.closest('.tab');
    if (!tab) return;
    state.tab = tab.dataset.tab;
    $$('.tab', $('#tabs')).forEach((t) => {
      const on = t === tab;
      t.classList.toggle('active', on);
      t.setAttribute('aria-selected', on ? 'true' : 'false');
    });
    renderChatList();
  });

  // Лента: реакции, ответы, переход к цитате, голосовые, картинки
  messagesEl.addEventListener('click', (e) => {
    const msgEl = e.target.closest('.msg');
    if (!msgEl) return;
    const msgId = Number(msgEl.dataset.id);

    // кнопка-реакция на сообщении
    const reactionBtn = e.target.closest('.reaction:not(.reaction-add)');
    if (reactionBtn) {
      toggleReaction(msgId, reactionBtn.dataset.emoji);
      return;
    }

    // действия при наведении
    const actionBtn = e.target.closest('[data-act]');
    if (actionBtn) {
      const act = actionBtn.dataset.act;
      if (act === 'reply') {
        const m = getActive().messages.find((x) => x.id === msgId);
        state.reply = {
          id: m.id,
          name: m.from === 'me' ? 'Вы' : (m.author || getActive().name),
          text: m.text || (m.image ? '📷 Фото' : m.voice ? '🎙 Голосовое сообщение' : ''),
        };
        renderComposerState();
        input.focus();
      } else if (act === 'react') {
        openEmojiPop(actionBtn, msgId);
      } else {
        toast('Дополнительные действия — в полной версии');
      }
      return;
    }

    // «+» добавить реакцию
    if (e.target.closest('.reaction-add')) {
      openEmojiPop(e.target.closest('.reaction-add'), msgId);
      return;
    }

    // переход к цитате
    const replyQuote = e.target.closest('.msg-reply');
    if (replyQuote) {
      const target = messagesEl.querySelector(`.msg[data-id="${replyQuote.dataset.goto}"]`);
      if (target) {
        target.scrollIntoView({ behavior: 'smooth', block: 'center' });
        target.classList.remove('flash');
        void target.offsetWidth;
        target.classList.add('flash');
      } else {
        toast('Сообщение находится выше или в другой части чата');
      }
      return;
    }

    // голосовое сообщение
    const playBtn = e.target.closest('.voice-play');
    if (playBtn) {
      toggleVoice(playBtn.closest('.voice'));
      return;
    }

    // просмотр картинки
    if (e.target.classList.contains('msg-image')) {
      window.open(e.target.src, '_blank', 'noopener');
    }
  });

  // Поповер реакций
  emojiPop.addEventListener('click', (e) => {
    const btn = e.target.closest('button[data-emoji]');
    if (!btn || popTargetMsgId == null) return;
    const id = popTargetMsgId;
    closeEmojiPop();
    toggleReaction(id, btn.dataset.emoji);
  });

  // Панель эмодзи композера
  emojiPanel.addEventListener('click', (e) => {
    const btn = e.target.closest('button[data-emoji]');
    if (!btn) return;
    insertEmoji(btn.dataset.emoji);
  });

  // Закрытие поповеров по клику мимо / Escape
  document.addEventListener('click', (e) => {
    if (!emojiPop.hidden && !emojiPop.contains(e.target) && !e.target.closest('[data-act="react"]') && !e.target.closest('.reaction-add')) {
      closeEmojiPop();
    }
    if (!emojiPanel.hidden && !emojiPanel.contains(e.target) && !e.target.closest('#emojiBtn')) {
      emojiPanel.hidden = true;
    }
  });

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      closeEmojiPop();
      emojiPanel.hidden = true;
      if (state.chatSearch.open) closeChatSearch();
      else if (state.reply) { state.reply = null; renderComposerState(); }
    }
  });

  // Композер
  input.addEventListener('input', () => {
    autoGrow();
    updateSendState();
  });

  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
      e.preventDefault();
      sendMessage();
    }
  });

  sendBtn.addEventListener('click', sendMessage);

  $('#replyBarClose').addEventListener('click', () => {
    state.reply = null;
    renderComposerState();
    input.focus();
  });

  $('#attachBtn').addEventListener('click', () => fileInput.click());
  $('#attachRemove').addEventListener('click', () => {
    state.pendingImage = null;
    fileInput.value = '';
    renderComposerState();
    updateSendState();
  });

  fileInput.addEventListener('change', () => {
    const file = fileInput.files && fileInput.files[0];
    if (!file) return;
    if (!file.type.startsWith('image/')) {
      toast('Пока поддерживаются только изображения 🖼');
      fileInput.value = '';
      return;
    }
    const reader = new FileReader();
    reader.onload = () => {
      state.pendingImage = { src: reader.result, name: file.name };
      renderComposerState();
      updateSendState();
      toast('Файл прикреплён — нажмите отправить');
    };
    reader.readAsDataURL(file);
  });

  $('#emojiBtn').addEventListener('click', (e) => {
    e.stopPropagation();
    toggleEmojiPanel();
  });

  // Шапка чата
  $('#chatSearchBtn').addEventListener('click', () => {
    state.chatSearch.open ? closeChatSearch() : openChatSearch();
  });
  $('#chatSearchClose').addEventListener('click', () => closeChatSearch());
  $('#msgSearch').addEventListener('input', (e) => {
    state.chatSearch.q = e.target.value;
    renderMessages();
  });
  $('#callBtn').addEventListener('click', () => toast('Голосовые звонки — скоро 🔜'));
  $('#videoBtn').addEventListener('click', () => toast('Видеозвонки — скоро 🔜'));
  $('#backBtn').addEventListener('click', () => {
    app.dataset.view = 'list';
  });

  // Рейл
  $('#profileBtn').addEventListener('click', () => {
    const dot = $('#myStatus');
    const isOnline = dot.classList.contains('dot-online');
    dot.classList.toggle('dot-online', !isOnline);
    dot.classList.toggle('dot-dnd', isOnline);
    dot.title = isOnline ? 'Не беспокоить' : 'В сети';
    toast(isOnline ? 'Статус: не беспокоить 🔕' : 'Статус: в сети ✅');
  });

  $$('.server[data-server]').forEach((btn) => {
    btn.addEventListener('click', () => {
      $$('.server[data-server]').forEach((s) => s.classList.remove('active'));
      btn.classList.add('active');
      toast('Сервер: ' + btn.dataset.server);
    });
  });

  $('#addServerBtn').addEventListener('click', () => toast('Добавление сервера — в полной версии'));
  $('#settingsBtn').addEventListener('click', () => toast('Настройки — в полной версии'));
  $('#newChatBtn').addEventListener('click', () => toast('Новый чат — в полной версии'));

  /* ---------------- Старт ---------------- */
  renderAll();
  scrollToBottom(false);
  updateSendState();
})();
