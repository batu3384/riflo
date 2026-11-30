import 'riflo_l10n.dart';

/// Merkezi kullanici-string yuzeyi. Her uye [RifloL10n] uzerinden aktif dilde
/// cozulur — lookup'lar build sirasinda okundugu icin dil degisimi tum agaci
/// yeniden kurunca otomatik tazelenir (apple L10n.s/L10n.f parity'si).
/// Uye adlari her iki dil tablosundaki key'lerle birebir aynidir; yeni string
/// eklerken once `riflo_l10n.dart` tablolarina EN+TR girdisi eklenir.
abstract final class S {
  static String get cancel => RifloL10n.t('cancel');
  static String get ok => RifloL10n.t('ok');
  static String get connect => RifloL10n.t('connect');
  static String get close => RifloL10n.t('close');
  static String get minimize => RifloL10n.t('minimize');
  static String get maximize => RifloL10n.t('maximize');
  static String get restore => RifloL10n.t('restore');
  static String get copy => RifloL10n.t('copy');
  static String get copied => RifloL10n.t('copied');
  static String get copyIdentity => RifloL10n.t('copyIdentity');
  static String get forget => RifloL10n.t('forget');
  static String get pair => RifloL10n.t('pair');
  static String get pairAndConnect => RifloL10n.t('pairAndConnect');
  static String get done => RifloL10n.t('done');
  static String get wake => RifloL10n.t('wake');
  static String get connectionRequest => RifloL10n.t('connectionRequest');
  static String connectionRequestDetail(String name) =>
      RifloL10n.f('connectionRequestDetail', {'name': name});
  static String get deny => RifloL10n.t('deny');
  static String get allow => RifloL10n.t('allow');
  static String get settingsSaveFailed => RifloL10n.t('settingsSaveFailed');

  static String get navDevices => RifloL10n.t('navDevices');
  static String get navThisMac => RifloL10n.t('navThisMac');
  static String get navSettings => RifloL10n.t('navSettings');

  static String get yourDevices => RifloL10n.t('yourDevices');
  static String get scanningNetwork => RifloL10n.t('scanningNetwork');
  static String get nearbyDevices => RifloL10n.t('nearbyDevices');
  static String get discoveryStarting => RifloL10n.t('discoveryStarting');
  static String get discoveryUnavailable => RifloL10n.t('discoveryUnavailable');
  static String get discoveryUnavailableHint =>
      RifloL10n.t('discoveryUnavailableHint');
  static String get discoveryHint => RifloL10n.t('discoveryHint');
  static String devicesFoundNearby(int count) => count == 1
      ? RifloL10n.t('deviceFoundNearby')
      : RifloL10n.f('devicesFoundNearby', {'count': count});
  static String deviceSummary(int total, int online) => RifloL10n.f(
    total == 1 ? 'deviceSummarySingle' : 'deviceSummary',
    {'total': total, 'online': online},
  );
  static String get connectOtherNetwork => RifloL10n.t('connectOtherNetwork');
  static String get connectById => RifloL10n.t('connectById');
  static String get connectOtherNetworkDetail =>
      RifloL10n.t('connectOtherNetworkDetail');
  static String get foundNearby => RifloL10n.t('foundNearby');
  static String get tapToPair => RifloL10n.t('tapToPair');
  static String get savedDevices => RifloL10n.t('savedDevices');
  static String get filterAll => RifloL10n.t('filterAll');
  static String get filterOnline => RifloL10n.t('filterOnline');
  static String get noDevicesInFilter => RifloL10n.t('noDevicesInFilter');
  static String get showAllDevices => RifloL10n.t('showAllDevices');
  static String get online => RifloL10n.t('online');
  static String get active => RifloL10n.t('active');
  static String get nearby => RifloL10n.t('nearby');
  static String get localNetwork => RifloL10n.t('localNetwork');
  static String get nearbyNotPaired => RifloL10n.t('nearbyNotPaired');
  static String get offline => RifloL10n.t('offline');
  static String get forgetDevice => RifloL10n.t('forgetDevice');
  static String get deviceActions => RifloL10n.t('deviceActions');
  static String get forgetDeviceTitle => RifloL10n.t('forgetDeviceTitle');
  static String forgetDeviceMessage(String name) =>
      RifloL10n.f('forgetDeviceMessage', {'name': name});
  static String get rifloStarting => RifloL10n.t('rifloStarting');
  static String get rifloCouldNotStart => RifloL10n.t('rifloCouldNotStart');
  static String get searchingForDevices => RifloL10n.t('searchingForDevices');
  static String get emptyLibraryHint => RifloL10n.t('emptyLibraryHint');
  static String get emptyStep1 => RifloL10n.t('emptyStep1');
  static String get emptyStep2 => RifloL10n.t('emptyStep2');
  static String get emptyStep3 => RifloL10n.t('emptyStep3');
  static String get sharingPromptTitle => RifloL10n.t('sharingPromptTitle');
  static String get sharingPromptDetail => RifloL10n.t('sharingPromptDetail');
  static String get turnOnRemoteAccess => RifloL10n.t('turnOnRemoteAccess');
  static String get wakePacketSent => RifloL10n.t('wakePacketSent');
  static String wakeUnavailable(Object error) =>
      RifloL10n.f('wakeUnavailable', {'error': error});
  static String lastConnected(String when) =>
      RifloL10n.f('lastConnected', {'when': when});

  static String get justNow => RifloL10n.t('justNow');
  static String get minuteOne => RifloL10n.t('minuteOne');
  static String minutesMany(int count) =>
      RifloL10n.f('minutesMany', {'count': count});
  static String get hourOne => RifloL10n.t('hourOne');
  static String hoursMany(int count) =>
      RifloL10n.f('hoursMany', {'count': count});
  static String get dayOne => RifloL10n.t('dayOne');
  static String daysMany(int count) =>
      RifloL10n.f('daysMany', {'count': count});
  static String get monthOne => RifloL10n.t('monthOne');
  static String monthsMany(int count) =>
      RifloL10n.f('monthsMany', {'count': count});
  static String get yearOne => RifloL10n.t('yearOne');
  static String yearsMany(int count) =>
      RifloL10n.f('yearsMany', {'count': count});

  static String pairWith(String name) =>
      RifloL10n.f('pairWith', {'name': name});
  static String get pairingInstructions => RifloL10n.t('pairingInstructions');
  static String get wrongOrExpiredCode => RifloL10n.t('wrongOrExpiredCode');
  static String get deviceUnreachable => RifloL10n.t('deviceUnreachable');
  static String get pairingFailed => RifloL10n.t('pairingFailed');
  static String get paired => RifloL10n.t('paired');
  static String get connectRemoteDevice => RifloL10n.t('connectRemoteDevice');
  static String get connectRemoteDetail => RifloL10n.t('connectRemoteDetail');
  static String get remoteIdentityHelp => RifloL10n.t('remoteIdentityHelp');
  static String get deviceIdentityLabel => RifloL10n.t('deviceIdentityLabel');
  static String get pairingCodeLabel => RifloL10n.t('pairingCodeLabel');

  static String get thisMac => RifloL10n.t('thisMac');
  static String devicesConnected(int count) => count == 1
      ? RifloL10n.t('deviceConnectedSingular')
      : RifloL10n.f('devicesConnected', {'count': count});
  static String get remoteAccessOff => RifloL10n.t('remoteAccessOff');
  static String get readyForConnections => RifloL10n.t('readyForConnections');
  static String get remoteAccess => RifloL10n.t('remoteAccess');
  static String get controlledRemotely => RifloL10n.t('controlledRemotely');
  static String get disconnectAll => RifloL10n.t('disconnectAll');
  static String get trayShow => RifloL10n.t('trayShow');
  static String get trayExit => RifloL10n.t('trayExit');
  static String get devicesCanConnectDetail =>
      RifloL10n.t('devicesCanConnectDetail');
  static String get addNewDevice => RifloL10n.t('addNewDevice');
  static String get addNewDeviceDetail => RifloL10n.t('addNewDeviceDetail');
  static String get pairingCodeRenewal => RifloL10n.t('pairingCodeRenewal');
  static String get showPairingCode => RifloL10n.t('showPairingCode');
  static String get connectFromOtherNetwork =>
      RifloL10n.t('connectFromOtherNetwork');
  static String get internetAccessDetail => RifloL10n.t('internetAccessDetail');
  static String get remoteIdentityInstructions =>
      RifloL10n.t('remoteIdentityInstructions');
  static String get devicesCanConnect => RifloL10n.t('devicesCanConnect');
  static String get unnamedDevice => RifloL10n.t('unnamedDevice');
  static String get removeAccess => RifloL10n.t('removeAccess');
  static String get options => RifloL10n.t('options');
  static String get startAtBoot => RifloL10n.t('startAtBoot');
  static String get startAtBootDetail => RifloL10n.t('startAtBootDetail');
  static String get askApproval => RifloL10n.t('askApproval');
  static String get approvalRequired => RifloL10n.t('approvalRequired');
  static String get unattendedAllowed => RifloL10n.t('unattendedAllowed');
  static String get allowUnattended => RifloL10n.t('allowUnattended');
  static String get confirmUnattended => RifloL10n.t('confirmUnattended');
  static String unattendedWarning(String name) =>
      RifloL10n.f('unattendedWarning', {'name': name});
  static String get approvalNotGranted => RifloL10n.t('approvalNotGranted');
  static String get videoStartupFailed => RifloL10n.t('videoStartupFailed');
  static String get askApprovalDetail => RifloL10n.t('askApprovalDetail');
  static String get blankDuringSessions => RifloL10n.t('blankDuringSessions');
  static String get blankDuringSessionsDetail =>
      RifloL10n.t('blankDuringSessionsDetail');
  static String get keepAwake => RifloL10n.t('keepAwake');
  static String get keepAwakeDetail => RifloL10n.t('keepAwakeDetail');
  static String get deviceIdentity => RifloL10n.t('deviceIdentity');
  static String get identityWhenEnabled => RifloL10n.t('identityWhenEnabled');

  static String get settings => RifloL10n.t('settings');
  static String get language => RifloL10n.t('language');
  static String get appLanguage => RifloL10n.t('appLanguage');
  static String get system => RifloL10n.t('system');
  static String get session => RifloL10n.t('session');
  static String get shareClipboard => RifloL10n.t('shareClipboard');
  static String get shareClipboardDetail => RifloL10n.t('shareClipboardDetail');
  static String get network => RifloL10n.t('network');
  static String get lanOnlyDetail => RifloL10n.t('lanOnlyDetail');
  static String get lanOnly => RifloL10n.t('lanOnly');
  static String get thisDevice => RifloL10n.t('thisDevice');
  static String get identitySecurityDetail =>
      RifloL10n.t('identitySecurityDetail');
  static String get noIdentityYet => RifloL10n.t('noIdentityYet');
  static String get pairedDevices => RifloL10n.t('pairedDevices');
  static String get pairedDevicesControlDetail =>
      RifloL10n.t('pairedDevicesControlDetail');
  static String get noPairedDevices => RifloL10n.t('noPairedDevices');
  static String get forgetClosesSession => RifloL10n.t('forgetClosesSession');
  static String get pairedDevicesHint => RifloL10n.t('pairedDevicesHint');
  static String forgetDeviceMessageSession(String name) =>
      RifloL10n.f('forgetDeviceMessageSession', {'name': name});

  static String connectingTo(String name) =>
      RifloL10n.f('connectingTo', {'name': name});
  static String get waitingForVideo => RifloL10n.t('waitingForVideo');
  static String get connectionFailed => RifloL10n.t('connectionFailed');
  static String get tryAgain => RifloL10n.t('tryAgain');
  static String get disconnect => RifloL10n.t('disconnect');
  static String get reconnecting => RifloL10n.t('reconnecting');
  static String reconnectAttempt(int attempt) =>
      RifloL10n.f('reconnectAttempt', {'attempt': attempt});
  static String get connectionLost => RifloL10n.t('connectionLost');
  static String get untrustedHost => RifloL10n.t('untrustedHost');
  static String get backToDevices => RifloL10n.t('backToDevices');
  static String get monitorAll => RifloL10n.t('monitorAll');
  static String get monitorScreen => RifloL10n.t('monitorScreen');
  static String get quality => RifloL10n.t('quality');
  static String get qualitySmooth => RifloL10n.t('qualitySmooth');
  static String get qualityBalanced => RifloL10n.t('qualityBalanced');
  static String get qualitySharp => RifloL10n.t('qualitySharp');
  static String get qualitySmoothHint => RifloL10n.t('qualitySmoothHint');
  static String get qualityBalancedHint => RifloL10n.t('qualityBalancedHint');
  static String get qualitySharpHint => RifloL10n.t('qualitySharpHint');
  static String get chat => RifloL10n.t('chat');
  static String get chatEmptyTitle => RifloL10n.t('chatEmptyTitle');
  static String get chatEmptyDetail => RifloL10n.t('chatEmptyDetail');
  static String get chatMessagePlaceholder =>
      RifloL10n.t('chatMessagePlaceholder');
  static String get chatSend => RifloL10n.t('chatSend');
  static String get chatSendFailed => RifloL10n.t('chatSendFailed');
  static String get hostChatDetail => RifloL10n.t('hostChatDetail');
  static String get openChat => RifloL10n.t('openChat');
  static String newMessages(int count) =>
      RifloL10n.f('newMessages', {'count': count});
  static String get chatRequiresActiveSession =>
      RifloL10n.t('chatRequiresActiveSession');
  static String get connectionDetails => RifloL10n.t('connectionDetails');
  static String get connection => RifloL10n.t('connection');
  static String get pathLabel => RifloL10n.t('pathLabel');
  static String get frameRate => RifloL10n.t('frameRate');
  static String get resolution => RifloL10n.t('resolution');
  static String get networkLatency => RifloL10n.t('networkLatency');
  static String get audioOn => RifloL10n.t('audioOn');
  static String get audio => RifloL10n.t('audio');
  static String get bitrate => RifloL10n.t('bitrate');
  static String get localNetworkPath => RifloL10n.t('localNetworkPath');
  static String get internetPath => RifloL10n.t('internetPath');

  static String get saveHere => RifloL10n.t('saveHere');
  static String get uploadHere => RifloL10n.t('uploadHere');
  static String get remoteHomeFolder => RifloL10n.t('remoteHomeFolder');
  static String get sendFiles => RifloL10n.t('sendFiles');
  static String get browseRemoteFiles => RifloL10n.t('browseRemoteFiles');
  static String get microphone => RifloL10n.t('microphone');
  static String get muteAudio => RifloL10n.t('muteAudio');
  static String get unmuteAudio => RifloL10n.t('unmuteAudio');

  static String get computer => RifloL10n.t('computer');
}
