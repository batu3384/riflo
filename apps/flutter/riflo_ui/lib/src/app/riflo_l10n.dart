import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// In-app localization — apple `RifloKit/L10n.swift` mimarisi parity'si.
///
/// - preference: "system" | "tr" | "en"; system'de PlatformDispatcher locale'i
///   cozumlenir (tr* -> tr, diger -> en).
/// - Ceviri tablolari apple L10n.swift'teki metinlerle birebir ayni; Turkce
///   degerler apple'in kaynak string'leri, Ingilizce degerler ceviri tablosunun
///   degerleri.
/// - Kalicilik: kucuk bir JSON ayar dosyasi (shared_preferences bagimliligi
///   yok). Testler dosya sistemine dokunmaz — store enjekte edilir.
/// - Reaktivite: ChangeNotifier; kok animasyon dinleyicisi tum agaci yeniden
///   kurar, lookup'lar build sirasinda tekrar okunur.
class RifloL10n extends ChangeNotifier {
  RifloL10n._();

  static final RifloL10n instance = RifloL10n._();

  /// Testlerde bellek store'a yonlendirmek icin. Production'da null -> dosya.
  static L10nStore? debugStore;

  L10nStore get _store => debugStore ?? L10nFileStore.instance;

  String _preference = 'system';

  /// Kayitli override: "system" | "tr" | "en".
  String get preference => _preference;

  /// System fallback uygulanmis aktif dil.
  String get active {
    switch (_preference) {
      case 'tr':
      case 'en':
        return _preference;
      default:
        return PlatformDispatcher.instance.locale.languageCode == 'tr'
            ? 'tr'
            : 'en';
    }
  }

  bool get isEnglish => active == 'en';

  /// Uygulama acilisinda bir kez cagrilir; dosya yoksa/bozuksa default.
  Future<void> load() async {
    try {
      final value = await _store.read();
      if (value != null &&
          (value == 'system' || value == 'tr' || value == 'en')) {
        _preference = value;
      }
    } catch (_) {
      // Ayar dosyasi okunamazsa system default ile devam — kalicilik
      // hatasi kullanici akisini hicbir zaman kirmamali.
    }
  }

  Future<void> setPreference(String value) async {
    if (value != 'system' && value != 'tr' && value != 'en') return;
    if (_preference == value) return;
    _preference = value;
    notifyListeners();
    try {
      await _store.write(value);
    } catch (_) {
      // Yazma hatasi sessiz — runtime dil degisimi yine de calisir.
    }
  }

  /// Testler icin: preference'i store'a yazmadan degistir + dinleyicileri uyar.
  void debugSetPreference(String value) {
    _preference = value;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Lookup
  // ---------------------------------------------------------------------------

  /// Aktif dilde [key] cevirisi. Eksik key EN'ye, o da yoksa key'in kendisine
  /// duser — hicbir lookup crash etmez, eksik ceviri review'da yakalanir.
  static String t(String key) {
    final lang = instance.active;
    if (_windowsOverridesActive) {
      final override = (lang == 'tr' ? trWindows : enWindows)[key];
      if (override != null) {
        return override;
      }
    }
    final table = lang == 'tr' ? tr : en;
    return table[key] ?? en[key] ?? key;
  }

  /// Parametreli varyant — tablo degerlerindeki `{ad}` yer tutuculari
  /// [args] ile degistirilir.
  static String f(String key, Map<String, Object> args) {
    var result = t(key);
    for (final entry in args.entries) {
      result = result.replaceAll('{${entry.key}}', '${entry.value}');
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Ceviri tablolari — key'ler riflo_strings.dart S uyesi adlariyla birebir.
  // Turkce degerler apple L10n.swift kaynak string'leriyle, Ingilizce degerler
  // apple'in EN tablosuyla ayni metindir.
  // ---------------------------------------------------------------------------

  static const Map<String, String> en = {
    // -- ortak
    'cancel': 'Cancel',
    'ok': 'OK',
    'connect': 'Connect',
    'close': 'Close',
    'minimize': 'Minimize',
    'maximize': 'Maximize',
    'restore': 'Restore',
    'copy': 'Copy',
    'copied': 'Copied',
    'copyIdentity': 'Copy identity',
    'forget': 'Forget',
    'pair': 'Pair',
    'pairAndConnect': 'Pair and connect',
    'done': 'Done',
    'wake': 'Wake',
    'connectionRequest': 'Connection request',
    'connectionRequestDetail': '{name} wants to control this computer.',
    'deny': 'Deny',
    'allow': 'Allow',
    'settingsSaveFailed': 'Setting could not be saved',
    // -- shell / sidebar
    'navDevices': 'Devices',
    'navThisMac': 'This Mac',
    'navSettings': 'Settings',
    // -- library
    'yourDevices': 'Your devices',
    'scanningNetwork': 'Scanning the network',
    'nearbyDevices': 'Nearby devices',
    'discoveryStarting': 'Starting local discovery…',
    'discoveryUnavailable': 'Local discovery is unavailable',
    'discoveryUnavailableHint': 'Check your network connection. You can still try connecting by ID.',
    'discoveryHint': 'Open Riflo on the computer you want to control. Turn on remote access and make sure both devices are on the same network.',
    'devicesFoundNearby': '{count} devices found nearby',
    'deviceFoundNearby': '1 device found nearby',
    'deviceSummary': '{total} devices · {online} online',
    'deviceSummarySingle': '1 device · {online} online',
    'connectOtherNetwork': 'Connect to a device on another network',
    'connectById': 'Connect by ID',
    'connectOtherNetworkDetail': 'Away from home or on cellular — via QR or identity, end-to-end encrypted',
    'foundNearby': 'Found nearby',
    'tapToPair': 'Tap to pair',
    'savedDevices': 'Saved devices',
    'filterAll': 'All',
    'filterOnline': 'Online',
    'noDevicesInFilter': 'No devices in this filter.',
    'showAllDevices': 'Show all devices',
    'online': 'Online',
    'active': 'Active',
    'nearby': 'Nearby',
    'localNetwork': 'Local network',
    'nearbyNotPaired': 'Nearby · not paired',
    'offline': 'Offline',
    'forgetDevice': 'Forget device',
    'deviceActions': 'Device actions',
    'forgetDeviceTitle': 'Forget this device?',
    'forgetDeviceMessage': 'The pairing with {name} will be removed. Reconnecting requires a new pairing code on the other device.',
    'rifloStarting': 'Riflo is starting…',
    'rifloCouldNotStart': 'Riflo could not start',
    'searchingForDevices': 'Searching for devices',
    'emptyLibraryHint': 'Open Riflo on the computer you want to control and enable remote access. If you are on the same network it will appear here automatically.',
    'emptyStep1': 'On the computer, open Riflo › Remote access',
    'emptyStep2': 'Show the pairing code',
    'emptyStep3': 'Tap the device here and enter the code',
    'sharingPromptTitle': 'Control this Mac from your iPhone',
    'sharingPromptDetail': 'Remote access is off — iPhones and other devices cannot see this Mac. When you turn it on, only paired devices can connect.',
    'turnOnRemoteAccess': 'Turn on remote access',
    'wakePacketSent':
        'Wake packet sent. The device will appear in the list once it boots.',
    'wakeUnavailable': 'Wake unavailable: {error}',
    'lastConnected': 'Last connected {when}',
    'justNow': 'just now',
    'minuteOne': '1 minute ago',
    'minutesMany': '{count} minutes ago',
    'hourOne': '1 hour ago',
    'hoursMany': '{count} hours ago',
    'dayOne': '1 day ago',
    'daysMany': '{count} days ago',
    'monthOne': '1 month ago',
    'monthsMany': '{count} months ago',
    'yearOne': '1 year ago',
    'yearsMany': '{count} years ago',
    // -- pairing
    'pairWith': 'Pair with {name}',
    'pairingInstructions':
        'Enter the 6-digit pairing code shown in Riflo on that device.',
    'wrongOrExpiredCode': 'Wrong or expired code. Enter the current code shown on the other device.',
    'deviceUnreachable': 'The device could not be reached. Make sure you are on the same network and Riflo is open.',
    'pairingFailed': 'Pairing failed.',
    'paired': 'Paired',
    'connectRemoteDevice': 'Connect to a remote device',
    'connectRemoteDetail':
        'For devices on other networks — end-to-end encrypted',
    'remoteIdentityHelp': 'Paste the device identity shown in Riflo on the other computer. On the first connection also enter the pairing code shown there; later connections do not need a code.',
    'deviceIdentityLabel': 'Device identity (64 characters)',
    'pairingCodeLabel': 'Pairing code',
    // -- this device
    'thisMac': 'This Mac',
    'devicesConnected': '{count} devices connected',
    'deviceConnectedSingular': '1 device connected',
    'remoteAccessOff': 'Remote access is off',
    'readyForConnections': 'Ready for connections',
    'remoteAccess': 'Remote access',
    'controlledRemotely': 'This device is being controlled right now',
    'disconnectAll': 'Disconnect all',
    'trayShow': 'Show Riflo',
    'trayExit': 'Exit',
    'devicesCanConnectDetail': 'Devices allowed to control this device',
    'addNewDevice': 'Add a new device',
    'addNewDeviceDetail': 'Open Riflo on an iPhone, iPad or another Mac, tap this Mac and enter the code. Each device pairs once.',
    'pairingCodeRenewal':
        'The code is single-use; it renews when used or after 2 minutes.',
    'showPairingCode': 'Show pairing code',
    'connectFromOtherNetwork': 'Connecting from another network',
    'internetAccessDetail': 'End-to-end encrypted connection over the internet. If a direct connection cannot be established, an encrypted relay is used; the relay cannot see the content.',
    'remoteIdentityInstructions': 'On the other device: Riflo › Connect to a remote device › paste this identity. If you have not paired before, also enter the code above.',
    'devicesCanConnect': 'Devices that can connect to this Mac',
    'unnamedDevice': 'Unnamed device',
    'removeAccess': 'Remove access',
    'options': 'Options',
    'startAtBoot': 'Start Riflo when the computer boots',
    'startAtBootDetail':
        'Remote access turns itself on even after the computer restarts.',
    'askApproval': 'Ask for approval on every connection',
    'approvalRequired': 'Approval required every time',
    'unattendedAllowed': 'Can connect without approval',
    'allowUnattended': 'Allow connections without approval',
    'confirmUnattended': 'Allow connections without approval?',
    'unattendedWarning':
        '{name} will be able to view and control this computer without asking each time.',
    'approvalNotGranted': 'The other device did not approve the connection.',
    'videoStartupFailed':
        'No image was received. Check screen sharing and capture permissions on the other device.',
    'askApprovalDetail':
        'Even paired devices wait for approval here before connecting.',
    'blankDuringSessions': 'Blank the screen during sessions',
    'blankDuringSessionsDetail': "The remote client keeps seeing the desktop; this Mac's screen shows only black",
    'keepAwake': 'Keep the Mac awake',
    'keepAwakeDetail': 'While remote access is on, the Mac does not sleep when idle; required for internet connections. The display still turns off.',
    'deviceIdentity': 'Device identity',
    'identityWhenEnabled': 'Created when remote access turns on',
    // -- settings
    'settings': 'Settings',
    'language': 'Language',
    'appLanguage': 'App language',
    'system': 'System',
    'session': 'Session',
    'shareClipboard': 'Share clipboard',
    'shareClipboardDetail':
        'Text and images you copy are sent to the remote device.',
    'network': 'Network',
    'lanOnlyDetail': 'When on, connections over the internet are disabled. The change takes effect after restarting the app.',
    'lanOnly': 'Local network only',
    'thisDevice': 'This device',
    'identitySecurityDetail': 'End-to-end encrypted. Only paired devices can connect; pairing is done once per device.',
    'noIdentityYet': 'No identity yet',
    'pairedDevices': 'Paired devices',
    'pairedDevicesControlDetail': 'Devices this device can control',
    'noPairedDevices': 'No paired devices yet.',
    'forgetClosesSession':
        'Active sessions with a forgotten device are closed.',
    'pairedDevicesHint':
        'Show the pairing code on the other device, then tap it in the list.',
    'forgetDeviceMessageSession': 'The pairing with {name} will be removed and any active session will close. Reconnecting requires a new pairing code on the other device.',
    // -- session
    'connectingTo': 'Connecting to {name}…',
    'waitingForVideo': 'Waiting for video…',
    'connectionFailed': 'Connection failed',
    'tryAgain': 'Try again',
    'disconnect': 'Disconnect',
    'reconnecting': 'Reconnecting…',
    'reconnectAttempt': 'Attempt {attempt}/4',
    'connectionLost': 'Connection lost.',
    'untrustedHost': 'Re-pairing required',
    'backToDevices': 'Back to devices',
    'monitorAll': 'All',
    'monitorScreen': 'Display',
    'quality': 'Quality',
    'qualitySmooth': 'Smooth',
    'qualityBalanced': 'Balanced',
    'qualitySharp': 'Sharp',
    'qualitySmoothHint': 'Up to 8 Mb/s',
    'qualityBalancedHint': 'Up to 20 Mb/s · 60 fps',
    'qualitySharpHint': 'Unlimited bitrate · 30 fps',
    'chat': 'Chat',
    'chatEmptyTitle': 'Chat with the remote side',
    'chatEmptyDetail': 'Messages travel end-to-end encrypted.',
    'chatMessagePlaceholder': 'Message',
    'chatSend': 'Send',
    'chatSendFailed': 'Could not send',
    'hostChatDetail': 'Messages from the connected client appear here; replies go to all connected clients.',
    'openChat': 'Open chat',
    'newMessages': '{count} new',
    'chatRequiresActiveSession': 'No client is connected right now.',
    'connectionDetails': 'Connection details',
    'connection': 'Connection',
    'pathLabel': 'Path',
    'frameRate': 'Frame rate',
    'resolution': 'Resolution',
    'networkLatency': 'Network latency',
    'audioOn': 'On',
    'audio': 'Audio',
    'bitrate': 'Bitrate',
    'localNetworkPath': 'Local network',
    'internetPath': 'Internet',
    // -- dosya aktarimi
    'saveHere': 'Save here',
    'uploadHere': 'Upload here',
    'remoteHomeFolder': 'Remote home folder',
    'sendFiles': 'Send files',
    'browseRemoteFiles': 'Browse remote files',
    'microphone': 'Microphone',
    'muteAudio': 'Mute audio',
    'unmuteAudio': 'Unmute audio',
    // -- platform
    'computer': 'Computer',
  };

  static const Map<String, String> tr = {
    // -- ortak
    'cancel': 'Vazgeç',
    'ok': 'Tamam',
    'connect': 'Bağlan',
    'close': 'Kapat',
    'minimize': 'Simge durumuna küçült',
    'maximize': 'Ekranı kapla',
    'restore': 'Önceki boyuta getir',
    'copy': 'Kopyala',
    'copied': 'Kopyalandı',
    'copyIdentity': 'Kimliği kopyala',
    'forget': 'Unut',
    'pair': 'Eşleş',
    'pairAndConnect': 'Eşleş ve bağlan',
    'done': 'Bitti',
    'wake': 'Uyandır',
    'connectionRequest': 'Bağlantı isteği',
    'connectionRequestDetail': '{name} bu bilgisayarı kontrol etmek istiyor.',
    'deny': 'Reddet',
    'allow': 'İzin ver',
    'settingsSaveFailed': 'Ayar kaydedilemedi',
    // -- shell / sidebar
    'navDevices': 'Cihazlar',
    'navThisMac': 'Bu Mac',
    'navSettings': 'Ayarlar',
    // -- library
    'yourDevices': 'Cihazlarınız',
    'scanningNetwork': 'Ağ taranıyor',
    'nearbyDevices': 'Yakındaki cihazlar',
    'discoveryStarting': 'Yerel ağ taraması başlatılıyor…',
    'discoveryUnavailable': 'Yerel ağ taraması kullanılamıyor',
    'discoveryUnavailableHint': 'Ağ bağlantınızı kontrol edin. Kimlikle bağlanmayı da deneyebilirsiniz.',
    'discoveryHint': 'Kontrol etmek istediğiniz bilgisayarda Riflo’yu açın. Uzaktan erişimi etkinleştirin ve iki cihazın aynı ağda olduğundan emin olun.',
    'devicesFoundNearby': 'Yakında {count} cihaz bulundu',
    'deviceFoundNearby': 'Yakında 1 cihaz bulundu',
    'deviceSummary': '{total} cihaz · {online} çevrimiçi',
    'deviceSummarySingle': '1 cihaz · {online} çevrimiçi',
    'connectOtherNetwork': 'Başka ağdaki cihaza bağlan',
    'connectById': 'Kimlikle bağlan',
    'connectOtherNetworkDetail': 'Evden uzaktayken veya hücresel veride — QR ya da kimlikle, uçtan uca şifreli',
    'foundNearby': 'Yakında bulundu',
    'tapToPair': 'Eşleşmek için dokunun',
    'savedDevices': 'Kayıtlı cihazlar',
    'filterAll': 'Tümü',
    'filterOnline': 'Çevrimiçi',
    'noDevicesInFilter': 'Bu filtrede cihaz yok.',
    'showAllDevices': 'Tüm cihazları göster',
    'online': 'Çevrimiçi',
    'active': 'Etkin',
    'nearby': 'Yakında',
    'localNetwork': 'Yerel ağ',
    'nearbyNotPaired': 'Yakında · eşleşmemiş',
    'offline': 'Çevrimdışı',
    'forgetDevice': 'Cihazı unut',
    'deviceActions': 'Cihaz eylemleri',
    'forgetDeviceTitle': 'Cihaz unutulsun mu?',
    'forgetDeviceMessage': '{name} ile eşleşme kaldırılır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.',
    'rifloStarting': 'Riflo hazırlanıyor…',
    'rifloCouldNotStart': 'Riflo başlatılamadı',
    'searchingForDevices': 'Cihazlar aranıyor',
    'emptyLibraryHint': 'Kontrol etmek istediğiniz bilgisayarda Riflo\'yu açıp uzaktan erişimi etkinleştirin. Aynı ağdaysa burada kendiliğinden belirir.',
    'emptyStep1': 'Bilgisayarda Riflo › Uzaktan erişimi açın',
    'emptyStep2': 'Eşleştirme kodunu gösterin',
    'emptyStep3': 'Burada cihaza dokunup kodu girin',
    'sharingPromptTitle': 'Bu Mac\'i iPhone\'dan kontrol edin',
    'sharingPromptDetail': 'Uzaktan erişim kapalı — iPhone ve diğer cihazlar bu Mac\'i göremez. Açtığınızda yalnızca eşleştirdiğiniz cihazlar bağlanabilir.',
    'turnOnRemoteAccess': 'Uzaktan erişimi aç',
    'wakePacketSent':
        'Uyandırma paketi gönderildi. Cihaz açılırsa listede belirir.',
    'wakeUnavailable': 'Uyandırılamadı: {error}',
    'lastConnected': 'Son bağlantı {when}',
    'justNow': 'az önce',
    'minuteOne': '1 dakika önce',
    'minutesMany': '{count} dakika önce',
    'hourOne': '1 saat önce',
    'hoursMany': '{count} saat önce',
    'dayOne': '1 gün önce',
    'daysMany': '{count} gün önce',
    'monthOne': '1 ay önce',
    'monthsMany': '{count} ay önce',
    'yearOne': '1 yıl önce',
    'yearsMany': '{count} yıl önce',
    // -- pairing
    'pairWith': '{name} ile eşleş',
    'pairingInstructions':
        'O cihazda Riflo\'da görünen 6 haneli eşleştirme kodunu girin.',
    'wrongOrExpiredCode':
        'Kod yanlış veya süresi dolmuş. Karşı cihazdaki güncel kodu girin.',
    'deviceUnreachable': 'Cihaza ulaşılamadı. Aynı ağda ve Riflo\'nun açık olduğundan emin olun.',
    'pairingFailed': 'Eşleştirme başarısız oldu.',
    'paired': 'Eşleşti',
    'connectRemoteDevice': 'Uzaktaki cihaza bağlan',
    'connectRemoteDetail': 'Farklı ağdaki cihazlar için — uçtan uca şifreli',
    'remoteIdentityHelp': 'Karşı bilgisayarda Riflo\'da görünen cihaz kimliğini yapıştırın. İlk bağlantıda oradaki eşleştirme kodunu da girin; sonraki bağlantılarda kod gerekmez.',
    'deviceIdentityLabel': 'Cihaz kimliği (64 karakter)',
    'pairingCodeLabel': 'Eşleştirme kodu',
    // -- this device
    'thisMac': 'Bu Mac',
    'devicesConnected': '{count} cihaz bağlı',
    'deviceConnectedSingular': '1 cihaz bağlı',
    'remoteAccessOff': 'Uzaktan erişim kapalı',
    'readyForConnections': 'Bağlantılara hazır',
    'remoteAccess': 'Uzaktan erişim',
    'controlledRemotely': 'Bu cihaz şu anda uzaktan kontrol ediliyor',
    'disconnectAll': 'Tüm bağlantıları kes',
    'trayShow': 'Riflo\'yu göster',
    'trayExit': 'Çıkış',
    'devicesCanConnectDetail': 'Bu cihazı kontrol edebilen cihazlar',
    'addNewDevice': 'Yeni cihaz ekle',
    'addNewDeviceDetail': 'iPhone, iPad veya başka bir Mac\'te Riflo\'yu açın, bu Mac\'e dokunun ve kodu girin. Her cihaz bir kez eşleşir.',
    'pairingCodeRenewal':
        'Kod tek kullanımlık; kullanılınca ya da 2 dakikada yenilenir.',
    'showPairingCode': 'Eşleştirme kodu göster',
    'connectFromOtherNetwork': 'Başka ağdan bağlanma',
    'internetAccessDetail': 'İnternet üzerinden uçtan uca şifreli bağlantı. Doğrudan bağlantı kurulamazsa şifreli röle kullanılır; röle içeriği göremez.',
    'remoteIdentityInstructions': 'Diğer cihazda: Riflo › Uzaktaki cihaza bağlan › bu kimliği yapıştırın. Daha önce eşleşmediyseniz yukarıdaki kodu da girin.',
    'devicesCanConnect': 'Bu Mac\'e bağlanabilen cihazlar',
    'unnamedDevice': 'Adsız cihaz',
    'removeAccess': 'Erişimi kaldır',
    'options': 'Seçenekler',
    'startAtBoot': 'Bilgisayar açılınca Riflo\'yu başlat',
    'startAtBootDetail':
        'Bilgisayar yeniden başlasa da uzaktan erişim kendiliğinden açılır.',
    'askApproval': 'Her bağlantıda onay iste',
    'approvalRequired': 'Her bağlantıda onay gerekir',
    'unattendedAllowed': 'Onaysız bağlanabilir',
    'allowUnattended': 'Onaysız bağlantıya izin ver',
    'confirmUnattended': 'Onaysız bağlantıya izin verilsin mi?',
    'unattendedWarning':
        '{name} bu bilgisayarı bağlantı başına onay almadan görebilir ve kontrol edebilir.',
    'approvalNotGranted': 'Karşı cihaz bağlantıyı onaylamadı.',
    'videoStartupFailed':
        'Görüntü alınamadı. Karşı cihazda ekran paylaşımını ve ekran kaydı izinlerini kontrol edin.',
    'askApprovalDetail':
        'Eşleşmiş cihazlar bile bağlanmadan önce burada onay bekler.',
    'blankDuringSessions': 'Bağlantı sırasında ekranı karart',
    'blankDuringSessionsDetail': 'Uzak istemci masaüstünü görmeye devam eder; bu Mac\'in ekranında yalnızca siyah görünür',
    'keepAwake': 'Mac\'i uyanık tut',
    'keepAwakeDetail': 'Uzaktan erişim açıkken Mac boşta uyumaz; internetten bağlanabilmek için gerekli. Ekran yine kapanır.',
    'deviceIdentity': 'Cihaz kimliği',
    'identityWhenEnabled': 'Uzaktan erişim açılınca oluşur',
    // -- settings
    'settings': 'Ayarlar',
    'language': 'Dil',
    'appLanguage': 'Uygulama dili',
    'system': 'Sistem',
    'session': 'Oturum',
    'shareClipboard': 'Panoyu paylaş',
    'shareClipboardDetail':
        'Kopyaladığınız metin ve görüntü karşı cihaza gider.',
    'network': 'Ağ',
    'lanOnlyDetail': 'Açıkken internet üzerinden bağlantı kurulmaz. Değişiklik uygulama yeniden açılınca geçerli olur.',
    'lanOnly': 'Yalnızca yerel ağ',
    'thisDevice': 'Bu cihaz',
    'identitySecurityDetail': 'Uçtan uca şifreli. Yalnızca eşleştiğiniz cihazlar bağlanabilir; eşleştirme her cihaz için bir kez yapılır.',
    'noIdentityYet': 'Kimlik henüz yok',
    'pairedDevices': 'Eşleşmiş cihazlar',
    'pairedDevicesControlDetail': 'Bu cihazın kontrol edebildiği cihazlar',
    'noPairedDevices': 'Henüz eşleşmiş cihaz yok.',
    'forgetClosesSession': 'Unutulan cihazla açık oturum kapanır.',
    'pairedDevicesHint':
        'Karşı cihazda eşleştirme kodunu gösterin, sonra listeden ona dokunun.',
    'forgetDeviceMessageSession': '{name} ile eşleşme kaldırılır. Açık oturum kapanır. Tekrar bağlanmak için karşı cihazda yeni bir eşleştirme kodu gerekir.',
    // -- session
    'connectingTo': '{name} bağlanıyor…',
    'waitingForVideo': 'Görüntü bekleniyor…',
    'connectionFailed': 'Bağlantı kurulamadı',
    'tryAgain': 'Tekrar dene',
    'disconnect': 'Bağlantıyı kes',
    'reconnecting': 'Bağlantı yeniden kuruluyor…',
    'reconnectAttempt': 'Deneme {attempt}/4',
    'connectionLost': 'Bağlantı koptu.',
    'untrustedHost': 'Yeniden eşleştirme gerekli',
    'backToDevices': 'Cihazlara dön',
    'monitorAll': 'Tümü',
    'monitorScreen': 'Ekran',
    'quality': 'Kalite',
    'qualitySmooth': 'Akıcı',
    'qualityBalanced': 'Dengeli',
    'qualitySharp': 'Keskin',
    'qualitySmoothHint': 'En fazla 8 Mb/s',
    'qualityBalancedHint': 'En fazla 20 Mb/s · 60 kare',
    'qualitySharpHint': 'Bit hızı serbest · 30 kare',
    'chat': 'Sohbet',
    'chatEmptyTitle': 'Karşı tarafla yazışın',
    'chatEmptyDetail': 'Mesajlar uçtan uca şifreli gider.',
    'chatMessagePlaceholder': 'Mesaj',
    'chatSend': 'Gönder',
    'chatSendFailed': 'Gönderilemedi',
    'hostChatDetail': 'Bağlı istemciden gelen mesajlar burada görünür; yanıtlar bağlı tüm istemcilere gider.',
    'openChat': 'Sohbeti aç',
    'newMessages': '{count} yeni',
    'chatRequiresActiveSession': 'Şu anda bağlı istemci yok.',
    'connectionDetails': 'Bağlantı detayları',
    'connection': 'Bağlantı',
    'pathLabel': 'Yol',
    'frameRate': 'Kare hızı',
    'resolution': 'Çözünürlük',
    'networkLatency': 'Ağ gecikmesi',
    'audioOn': 'Açık',
    'audio': 'Ses',
    'bitrate': 'Bit hızı',
    'localNetworkPath': 'Yerel ağ',
    'internetPath': 'İnternet',
    // -- dosya aktarimi
    'saveHere': 'Buraya kaydet',
    'uploadHere': 'Buraya yükle',
    'remoteHomeFolder': 'Uzak ana klasör',
    'sendFiles': 'Dosya gönder',
    'browseRemoteFiles': 'Uzak dosyalara göz at',
    'microphone': 'Mikrofon',
    'muteAudio': 'Sesi kapat',
    'unmuteAudio': 'Sesi aç',
    // -- platform
    'computer': 'Bilgisayar',
  };

  // ---------------------------------------------------------------------------
  // Windows override'lari — "Mac" isimlendirmesi apple parity'sidir; windows'ta
  // bu-cihaz referanslari PC/bilgisayar olur. Uzaktaki macOS cihazlari kasteden
  // string'ler (filterMac gibi) override edilmez.
  // ---------------------------------------------------------------------------

  static const Map<String, String> enWindows = {
    'navThisMac': 'This PC',
    'sharingPromptTitle': 'Control this PC from your iPhone',
    'sharingPromptDetail': 'Remote access is off — iPhones and other devices cannot see this PC. When you turn it on, only paired devices can connect.',
    'thisMac': 'This PC',
    'addNewDeviceDetail': 'Open Riflo on an iPhone, iPad or another computer, tap this PC and enter the code. Each device pairs once.',
    'devicesCanConnect': 'Devices that can connect to this PC',
    'blankDuringSessionsDetail': "The remote client keeps seeing the desktop; this PC's screen shows only black",
    'keepAwake': 'Keep the PC awake',
    'keepAwakeDetail': 'While remote access is on, the PC does not sleep when idle; required for internet connections. The display still turns off.',
  };

  static const Map<String, String> trWindows = {
    'navThisMac': 'Bu Bilgisayar',
    'sharingPromptTitle': 'Bu bilgisayarı iPhone\'dan kontrol edin',
    'sharingPromptDetail': 'Uzaktan erişim kapalı — iPhone ve diğer cihazlar bu bilgisayarı göremez. Açtığınızda yalnızca eşleştirdiğiniz cihazlar bağlanabilir.',
    'thisMac': 'Bu Bilgisayar',
    'addNewDeviceDetail': 'iPhone, iPad veya başka bir bilgisayarda Riflo\'yu açın, bu bilgisayara dokunun ve kodu girin. Her cihaz bir kez eşleşir.',
    'devicesCanConnect': 'Bu bilgisayara bağlanabilen cihazlar',
    'blankDuringSessionsDetail': 'Uzak istemci masaüstünü görmeye devam eder; bu bilgisayarın ekranında yalnızca siyah görünür',
    'keepAwake': 'Bilgisayarı uyanık tut',
    'keepAwakeDetail': 'Uzaktan erişim açıkken bilgisayar boşta uyumaz; internetten bağlanabilmek için gerekli. Ekran yine kapanır.',
  };

  /// Windows override cozumunu test ortaminda zorlamak icin; production'da
  /// Platform.isWindows okunur.
  static bool? debugWindowsOverride;

  static bool get _windowsOverridesActive =>
      debugWindowsOverride ?? (!kIsWeb && Platform.isWindows);
}

/// Kalicilik sinifi — testlerde bellek implementasyonu enjekte edilir.
abstract interface class L10nStore {
  Future<String?> read();
  Future<void> write(String value);
}

/// Bellek store — widget/birim testleri icin.
class L10nMemoryStore implements L10nStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String newValue) async {
    value = newValue;
  }
}

/// Rust host ayarlariyla birlesik tek JSON ayar dosyasi.
/// macOS: ~/Library/Application Support/riflo-flutter/ui-settings.json
/// Windows: %APPDATA%/RifloFlutter/ui-settings.json
/// Linux: $XDG_DATA_HOME/riflo-flutter/ui-settings.json (~/.local/share fallback)
/// Test/harness override: RIFLO_FLUTTER_DATA_DIR.
///
/// `language` disindaki key'ler rust tarafinin host ayarlaridir; write merge
/// yapar ve onlari korur. Eski `Application Support/riflo` konumundaki dil
/// tercihi ilk okumada fallback olarak kullanilir.
class L10nFileStore implements L10nStore {
  L10nFileStore({required this.file, this.legacyFile});

  static L10nFileStore? _instance;

  static L10nFileStore get instance => _instance ??= L10nFileStore(
    file: File('${_appDataDir()}/ui-settings.json'),
    legacyFile: File('${_legacyConfigDir()}/riflo/ui-settings.json'),
  );

  final File file;
  final File? legacyFile;

  static String _appDataDir() {
    final env = Platform.environment;
    final override = env['RIFLO_FLUTTER_DATA_DIR'];
    if (override != null && override.isNotEmpty) return override;
    if (Platform.isMacOS) {
      return '${env['HOME']}/Library/Application Support/riflo-flutter';
    }
    if (Platform.isWindows) {
      return '${env['APPDATA'] ?? env['USERPROFILE'] ?? '.'}/RifloFlutter';
    }
    final xdg = env['XDG_DATA_HOME'] ?? '${env['HOME']}/.local/share';
    return '$xdg/riflo-flutter';
  }

  static String _legacyConfigDir() {
    final env = Platform.environment;
    if (Platform.isMacOS) return '${env['HOME']}/Library/Application Support';
    if (Platform.isWindows) return env['APPDATA'] ?? env['USERPROFILE'] ?? '.';
    return env['XDG_CONFIG_HOME'] ?? '${env['HOME']}/.config';
  }

  Future<String?> _readLanguage(File source) async {
    try {
      if (!source.existsSync()) return null;
      final decoded = jsonDecode(await source.readAsString());
      if (decoded is Map<String, dynamic>) {
        final value = decoded['language'];
        if (value is String) return value;
      }
    } catch (_) {
      // Bozuk/erisilemez ayar dosyasi null'a duser — caller default uygular.
    }
    return null;
  }

  @override
  Future<String?> read() async {
    final current = await _readLanguage(file);
    if (current != null) return current;
    final legacy = legacyFile;
    return legacy == null ? null : _readLanguage(legacy);
  }

  @override
  Future<void> write(String value) async {
    await file.parent.create(recursive: true);
    final object = <String, dynamic>{};
    try {
      if (file.existsSync()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) object.addAll(decoded);
      }
    } catch (_) {
      // Bozuk dosya kullanicinin dil secimini kaybetmemek icin temiz merge ile
      // yeniden yazilir; host ayarlari rust tarafinda default+sonraki yazimla toparlanir.
    }
    object['language'] = value;
    // Bozuk yazima karsi once gecici dosya, sonra rename.
    final tmp = File('${file.path}.tmp');
    final encoded = jsonEncode(object);
    await tmp.writeAsString(encoded);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      // Windows rename hedef mevcutsa bazı Flutter/Dart runtime kombinasyonlarında
      // replace etmiyor. Ayar kaybı rename yarışından daha kötü; küçük JSON için
      // direct-write fallback'i bilinçli.
      await file.writeAsString(encoded);
      if (tmp.existsSync()) await tmp.delete();
    }
  }
}
