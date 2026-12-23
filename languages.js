// Переводим только заранее известные элементы интерфейса, никогда не сообщения пользователей.
(() => {
  const languages={ru:'Русский',en:'English',es:'Español',de:'Deutsch',fr:'Français',it:'Italiano',pt:'Português',tr:'Türkçe',uk:'Українська',zh:'中文'};
  const codes=Object.keys(languages);
  // Каждая строка: русский оригинал и девять переводов в порядке списка языков.
  const rows=[
['Точка — пространство для общения','Tochka — a place to connect','Tochka — un espacio para conversar','Tochka — Raum für Gespräche','Tochka — un espace pour échanger','Tochka — uno spazio per parlare','Tochka — um espaço para conversar','Tochka — sohbet alanı','Точка — простір для спілкування','Tochka — 交流空间'],
['Создать аккаунт','Create account','Crear cuenta','Konto erstellen','Créer un compte','Crea account','Criar conta','Hesap oluştur','Створити обліковий запис','创建账户'],
['Поиск в переписке','Search in chat','Buscar en el chat','Im Chat suchen','Rechercher dans la discussion','Cerca nella chat','Pesquisar na conversa','Sohbette ara','Пошук у розмові','搜索聊天'],
['Сообщения','Messages','Mensajes','Nachrichten','Messages','Messaggi','Mensagens','Mesajlar','Повідомлення','消息'],
['Друзья','Friends','Amigos','Freunde','Amis','Amici','Amigos','Arkadaşlar','Друзі','好友'],
['Все','All','Todos','Alle','Tous','Tutti','Todos','Tümü','Усі','全部'],
['Личные','Direct','Privados','Direkt','Privés','Diretti','Diretas','Özel','Особисті','私信'],
['Группы','Groups','Grupos','Gruppen','Groupes','Gruppi','Grupos','Gruplar','Групи','群组'],
['Входящие','Incoming','Entrantes','Eingehend','Reçues','Ricevute','Recebidos','Gelen','Вхідні','收到'],
['Исходящие','Outgoing','Enviadas','Ausgehend','Envoyées','Inviate','Enviados','Gönderilen','Вихідні','已发送'],
['Добавить в друзья','Add friend','Añadir amigo','Freund hinzufügen','Ajouter un ami','Aggiungi amico','Adicionar amigo','Arkadaş ekle','Додати в друзі','添加好友'],
['ДОБАВИТЬ В ДРУЗЬЯ','ADD FRIEND','AÑADIR AMIGO','FREUND HINZUFÜGEN','AJOUTER UN AMI','AGGIUNGI AMICO','ADICIONAR AMIGO','ARKADAŞ EKLE','ДОДАТИ В ДРУЗІ','添加好友'],
['Отправить заявку','Send request','Enviar solicitud','Anfrage senden','Envoyer la demande','Invia richiesta','Enviar pedido','İstek gönder','Надіслати запит','发送请求'],
['НЕДАВНИЕ СООБЩЕНИЯ','RECENT MESSAGES','MENSAJES RECIENTES','LETZTE NACHRICHTEN','MESSAGES RÉCENTS','MESSAGGI RECENTI','MENSAGENS RECENTES','SON MESAJLAR','НЕДАВНІ ПОВІДОМЛЕННЯ','最近消息'],
['ТЕКСТОВЫЕ КАНАЛЫ','TEXT CHANNELS','CANALES DE TEXTO','TEXTKANÄLE','SALONS TEXTUELS','CANALI TESTUALI','CANAIS DE TEXTO','METİN KANALLARI','ТЕКСТОВІ КАНАЛИ','文字频道'],
['ГОЛОСОВЫЕ КАНАЛЫ','VOICE CHANNELS','CANALES DE VOZ','SPRACHKANÄLE','SALONS VOCAUX','CANALI VOCALI','CANAIS DE VOZ','SES KANALLARI','ГОЛОСОВІ КАНАЛИ','语音频道'],
['ВАШЕ ПРОСТРАНСТВО','YOUR SPACE','TU ESPACIO','DEIN BEREICH','VOTRE ESPACE','IL TUO SPAZIO','SEU ESPAÇO','ALANINIZ','ВАШ ПРОСТІР','您的空间'],
['Войти','Sign in','Entrar','Anmelden','Connexion','Accedi','Entrar','Giriş yap','Увійти','登录'],
['Регистрация','Sign up','Registrarse','Registrieren','Inscription','Registrati','Cadastrar','Kaydol','Реєстрація','注册'],
['Никнейм','Display name','Nombre visible','Anzeigename','Nom affiché','Nome visualizzato','Nome de exibição','Görünen ad','Ім’я','显示名称'],
['Имя пользователя','Username','Usuario','Benutzername','Nom d’utilisateur','Nome utente','Nome de usuário','Kullanıcı adı','Ім’я користувача','用户名'],
['Пароль','Password','Contraseña','Passwort','Mot de passe','Password','Senha','Parola','Пароль','密码'],
['Отправить','Send','Enviar','Senden','Envoyer','Invia','Enviar','Gönder','Надіслати','发送'],
['Сохранить','Save','Guardar','Speichern','Enregistrer','Salva','Salvar','Kaydet','Зберегти','保存'],
['Редактировать профиль','Edit profile','Editar perfil','Profil bearbeiten','Modifier le profil','Modifica profilo','Editar perfil','Profili düzenle','Редагувати профіль','编辑资料'],
['О себе','About me','Sobre mí','Über mich','À propos','Su di me','Sobre mim','Hakkımda','Про себе','关于我'],
['Учётная запись','Account','Cuenta','Konto','Compte','Account','Conta','Hesap','Обліковий запис','账户'],
['Пароль и безопасность','Password and security','Contraseña y seguridad','Passwort und Sicherheit','Mot de passe et sécurité','Password e sicurezza','Senha e segurança','Parola ve güvenlik','Пароль і безпека','密码与安全'],
['Данные и конфиденциальность','Data and privacy','Datos y privacidad','Daten und Datenschutz','Données et confidentialité','Dati e privacy','Dados e privacidade','Veriler ve gizlilik','Дані та конфіденційність','数据与隐私'],
['Голос и видео','Voice and video','Voz y vídeo','Sprache und Video','Voix et vidéo','Voce e video','Voz e vídeo','Ses ve görüntü','Голос і відео','语音和视频'],
['Внешний вид','Appearance','Apariencia','Darstellung','Apparence','Aspetto','Aparência','Görünüm','Зовнішній вигляд','外观'],
['Уведомления','Notifications','Notificaciones','Benachrichtigungen','Notifications','Notifiche','Notificações','Bildirimler','Сповіщення','通知'],
['Специальные возможности','Accessibility','Accesibilidad','Barrierefreiheit','Accessibilité','Accessibilità','Acessibilidade','Erişilebilirlik','Спеціальні можливості','无障碍'],
['Язык и время','Language and time','Idioma y hora','Sprache und Uhrzeit','Langue et heure','Lingua e ora','Idioma e hora','Dil ve saat','Мова і час','语言和时间'],
['Язык интерфейса','Interface language','Idioma de la interfaz','Oberflächensprache','Langue de l’interface','Lingua dell’interfaccia','Idioma da interface','Arayüz dili','Мова інтерфейсу','界面语言'],
['Формат времени','Time format','Formato de hora','Zeitformat','Format de l’heure','Formato ora','Formato de hora','Saat biçimi','Формат часу','时间格式'],
['24 часа','24-hour','24 horas','24 Stunden','24 heures','24 ore','24 horas','24 saat','24 години','24小时'],
['12 часов','12-hour','12 horas','12 Stunden','12 heures','12 ore','12 horas','12 saat','12 годин','12小时'],
['Микрофон','Microphone','Micrófono','Mikrofon','Microphone','Microfono','Microfone','Mikrofon','Мікрофон','麦克风'],
['Динамик','Speaker','Altavoz','Lautsprecher','Haut-parleur','Altoparlante','Alto-falante','Hoparlör','Динамік','扬声器'],
['Камера','Camera','Cámara','Kamera','Caméra','Fotocamera','Câmera','Kamera','Камера','摄像头'],
['По умолчанию','Default','Predeterminado','Standard','Par défaut','Predefinito','Padrão','Varsayılan','Типово','默认'],
['Проверить микрофон','Test microphone','Probar micrófono','Mikrofon testen','Tester le micro','Prova microfono','Testar microfone','Mikrofonu test et','Перевірити мікрофон','测试麦克风'],
['Проверить камеру','Test camera','Probar cámara','Kamera testen','Tester la caméra','Prova fotocamera','Testar câmera','Kamerayı test et','Перевірити камеру','测试摄像头'],
['Удалить чат','Delete chat','Eliminar chat','Chat löschen','Supprimer le chat','Elimina chat','Excluir conversa','Sohbeti sil','Видалити чат','删除聊天'],
['Новый чат','New chat','Nuevo chat','Neuer Chat','Nouvelle discussion','Nuova chat','Nova conversa','Yeni sohbet','Новий чат','新聊天'],
['Назад','Back','Atrás','Zurück','Retour','Indietro','Voltar','Geri','Назад','返回'],
['Закрыть','Close','Cerrar','Schließen','Fermer','Chiudi','Fechar','Kapat','Закрити','关闭'],
['Настройки','Settings','Ajustes','Einstellungen','Paramètres','Impostazioni','Configurações','Ayarlar','Налаштування','设置'],
['Напишите сообщение...','Write a message...','Escribe un mensaje...','Nachricht schreiben...','Écrire un message...','Scrivi un messaggio...','Escreva uma mensagem...','Mesaj yazın...','Напишіть повідомлення...','输入消息...'],
['Поиск в этой переписке','Search this chat','Buscar en este chat','Diesen Chat durchsuchen','Rechercher dans ce chat','Cerca in questa chat','Pesquisar nesta conversa','Bu sohbette ara','Пошук у цій розмові','搜索此聊天'],
['Поиск сообщений','Search messages','Buscar mensajes','Nachrichten suchen','Rechercher des messages','Cerca messaggi','Pesquisar mensagens','Mesaj ara','Пошук повідомлень','搜索消息'],
['Новая электронная почта','New email','Nuevo correo','Neue E-Mail','Nouvel e-mail','Nuova email','Novo e-mail','Yeni e-posta','Нова електронна пошта','新邮箱'],
['Изменить почту','Change email','Cambiar correo','E-Mail ändern','Changer l’e-mail','Cambia email','Alterar e-mail','E-postayı değiştir','Змінити пошту','更改邮箱'],
['Пометить чат прочитанным','Mark chat as read','Marcar chat como leído','Chat als gelesen markieren','Marquer la discussion comme lue','Segna chat come letta','Marcar conversa como lida','Sohbeti okundu olarak işaretle','Позначити чат прочитаним','将聊天标为已读'],
['Пометить сообщество прочитанным','Mark community as read','Marcar comunidad como leída','Community als gelesen markieren','Marquer la communauté comme lue','Segna comunità come letta','Marcar comunidade como lida','Topluluğu okundu olarak işaretle','Позначити спільноту прочитаною','将社区标为已读'],
['Пометить весь чат прочитанным, включая ещё не загруженные сообщения?','Mark the entire chat as read, including messages not yet loaded?','¿Marcar todo el chat como leído, incluidos los mensajes aún no cargados?','Den ganzen Chat einschließlich noch nicht geladener Nachrichten als gelesen markieren?','Marquer toute la discussion comme lue, y compris les messages non chargés ?','Segnare tutta la chat come letta, inclusi i messaggi non ancora caricati?','Marcar toda a conversa como lida, incluindo mensagens ainda não carregadas?','Henüz yüklenmemiş mesajlar dahil tüm sohbet okundu olarak işaretlensin mi?','Позначити весь чат прочитаним, включно з іще не завантаженими повідомленнями?','将整个聊天标为已读，包括尚未加载的消息？'],
['Пометить прочитанными все текстовые каналы сообщества, включая ещё не загруженные сообщения?','Mark all community text channels as read, including messages not yet loaded?','¿Marcar como leídos todos los canales de texto, incluidos los mensajes aún no cargados?','Alle Textkanäle einschließlich noch nicht geladener Nachrichten als gelesen markieren?','Marquer tous les salons textuels comme lus, y compris les messages non chargés ?','Segnare come letti tutti i canali testuali, inclusi i messaggi non ancora caricati?','Marcar todos os canais de texto como lidos, incluindo mensagens ainda não carregadas?','Henüz yüklenmemiş mesajlar dahil tüm metin kanalları okundu olarak işaretlensin mi?','Позначити прочитаними всі текстові канали спільноти, включно з іще не завантаженими повідомленнями?','将社区的所有文字频道标为已读，包括尚未加载的消息？'],
['Отмечено прочитанным.','Marked as read.','Marcado como leído.','Als gelesen markiert.','Marqué comme lu.','Segnato come letto.','Marcado como lido.','Okundu olarak işaretlendi.','Позначено прочитаним.','已标为已读。'],
['Пометить непрочитанным отсюда','Mark unread from here','Marcar como no leído desde aquí','Ab hier als ungelesen markieren','Marquer comme non lu à partir d’ici','Segna come non letto da qui','Marcar como não lido a partir daqui','Buradan itibaren okunmadı olarak işaretle','Позначити непрочитаним звідси','从此处标为未读'],
['Продолжить чтение','Resume reading','Continuar leyendo','Weiterlesen','Reprendre la lecture','Riprendi la lettura','Continuar lendo','Okumaya devam et','Продовжити читання','继续阅读'],
['Отмечаем сообщения непрочитанными…','Marking messages unread…','Marcando mensajes como no leídos…','Nachrichten werden als ungelesen markiert…','Marquage des messages comme non lus…','Contrassegno dei messaggi come non letti…','Marcando mensagens como não lidas…','Mesajlar okunmadı olarak işaretleniyor…','Позначаємо повідомлення непрочитаними…','正在将消息标为未读…'],
['Сообщения отмечены непрочитанными. Автоматическое прочтение приостановлено.','Messages marked unread. Automatic read marking is paused.','Mensajes marcados como no leídos. La lectura automática está en pausa.','Nachrichten als ungelesen markiert. Automatisches Lesen pausiert.','Messages marqués comme non lus. La lecture automatique est suspendue.','Messaggi segnati come non letti. Lettura automatica in pausa.','Mensagens marcadas como não lidas. Leitura automática pausada.','Mesajlar okunmadı olarak işaretlendi. Otomatik okuma duraklatıldı.','Повідомлення позначено непрочитаними. Автоматичне прочитання призупинено.','消息已标为未读。自动标记已读已暂停。'],
['Текст и ввод','Text and input','Texto y entrada','Text und Eingabe','Texte et saisie','Testo e input','Texto e entrada','Metin ve giriş','Текст і введення','文字与输入'],
['Режим отправки сообщений','Message sending mode','Modo de envío','Modus zum Senden','Mode d’envoi des messages','Modalità di invio','Modo de envio','Mesaj gönderme modu','Режим надсилання повідомлень','消息发送模式'],
['Enter — отправить, Shift+Enter — новая строка','Enter — send, Shift+Enter — new line','Enter — enviar, Shift+Enter — nueva línea','Enter — senden, Shift+Enter — neue Zeile','Entrée — envoyer, Maj+Entrée — nouvelle ligne','Invio — invia, Maiusc+Invio — nuova riga','Enter — enviar, Shift+Enter — nova linha','Enter — gönder, Shift+Enter — yeni satır','Enter — надіслати, Shift+Enter — новий рядок','Enter — 发送，Shift+Enter — 换行'],
['Ctrl/⌘+Enter — отправить, Enter — новая строка','Ctrl/⌘+Enter — send, Enter — new line','Ctrl/⌘+Enter — enviar, Enter — nueva línea','Strg/⌘+Enter — senden, Enter — neue Zeile','Ctrl/⌘+Entrée — envoyer, Entrée — nouvelle ligne','Ctrl/⌘+Invio — invia, Invio — nuova riga','Ctrl/⌘+Enter — enviar, Enter — nova linha','Ctrl/⌘+Enter — gönder, Enter — yeni satır','Ctrl/⌘+Enter — надіслати, Enter — новий рядок','Ctrl/⌘+Enter — 发送，Enter — 换行'],
['Всегда показывать счётчик символов','Always show character count','Mostrar siempre el contador de caracteres','Zeichenzähler immer anzeigen','Toujours afficher le nombre de caractères','Mostra sempre il conteggio dei caratteri','Sempre mostrar contagem de caracteres','Karakter sayısını her zaman göster','Завжди показувати лічильник символів','始终显示字符计数'],
['Восстановить настройки ввода','Reset input settings','Restablecer ajustes de entrada','Eingabeeinstellungen zurücksetzen','Réinitialiser la saisie','Ripristina impostazioni di input','Redefinir configurações de entrada','Giriş ayarlarını sıfırla','Скинути налаштування введення','重置输入设置'],
['Символов','Characters','Caracteres','Zeichen','Caractères','Caratteri','Caracteres','Karakter','Символів','字符'],
['Размер текста сообщений','Message text size','Tamaño del texto','Nachrichtentextgröße','Taille du texte','Dimensione testo','Tamanho do texto','Mesaj yazı boyutu','Розмір тексту повідомлень','消息文字大小'],
['Компактные сообщения','Compact messages','Mensajes compactos','Kompakte Nachrichten','Messages compacts','Messaggi compatti','Mensagens compactas','Kompakt mesajlar','Компактні повідомлення','紧凑消息'],
['Выйти из аккаунта','Sign out','Cerrar sesión','Abmelden','Déconnexion','Esci','Sair','Çıkış yap','Вийти з облікового запису','退出账户']
  ];
  const dictionary=new Map(rows.map(row=>[row[0],row])); let language='ru';try{const saved=localStorage.getItem('vste-language');if(codes.includes(saved))language=saved;}catch(_){}
  const nodes=[],attrs=[];const excluded='#messages,#room-list,#friends-list,#blocked-list,#profile-name,#chat-title,#chat-subtitle,#user-card-dialog,#toast';
  const walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);let node;while((node=walker.nextNode())){if(node.parentElement?.closest(excluded))continue;const original=node.nodeValue,trimmed=original.trim();if(dictionary.has(trimmed))nodes.push({node,original,trimmed});}
  for(const el of document.querySelectorAll('[placeholder],[title],[aria-label]')){if(el.closest(excluded))continue;for(const name of ['placeholder','title','aria-label']){const original=el.getAttribute(name);if(dictionary.has(original))attrs.push({el,name,original});}}
  function t(text){const row=dictionary.get(text);return row ? row[codes.indexOf(language)] : text;}
  function apply(){document.documentElement.lang=language;document.title=t('Точка — пространство для общения');for(const item of nodes)if(item.node.isConnected)item.node.nodeValue=item.original.replace(item.trimmed,t(item.trimmed));for(const item of attrs)if(item.el.isConnected)item.el.setAttribute(item.name,t(item.original));for(const [id,ru] of [['account','Учётная запись'],['security','Пароль и безопасность'],['privacy','Данные и конфиденциальность'],['voice','Голос и видео'],['appearance','Внешний вид'],['composer','Текст и ввод'],['notifications','Уведомления'],['accessibility','Специальные возможности'],['time','Язык и время']]){const b=document.querySelector(`[data-settings-tab="${id}"]`);if(b){if(!b.dataset.icon)b.dataset.icon=b.textContent.trim().split(/\s/)[0];b.textContent=b.dataset.icon+'  '+t(ru);}}for(const sel of document.querySelectorAll('#auth-language,#language-select'))sel.value=language;document.dispatchEvent(new CustomEvent('vste-language-changed',{detail:{language}}));}
  for(const select of document.querySelectorAll('#auth-language,#language-select')){for(const [code,label] of Object.entries(languages))select.add(new Option(label,code));select.addEventListener('change',()=>setLanguage(select.value));}
  function setLanguage(code){if(!codes.includes(code))return;language=code;try{localStorage.setItem('vste-language',code)}catch(_){}apply();}
  window.VsteI18n={t,setLanguage,getLanguage:()=>language,languages};apply();
})();
