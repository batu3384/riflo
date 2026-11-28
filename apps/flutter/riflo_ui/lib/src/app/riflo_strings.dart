/// Centralized user-facing strings. l10n architecture arrives in a later slice;
/// keys already follow the macOS English copy in RifloKit/L10n.swift.
abstract final class S {
  static const cancel = 'Cancel';
  static const ok = 'OK';
  static const connect = 'Connect';
  static const close = 'Close';
  static const copy = 'Copy';
  static const copied = 'Copied';
  static const copyIdentity = 'Copy identity';
  static const forget = 'Forget';
  static const pair = 'Pair';
  static const pairAndConnect = 'Pair and connect';
  static const done = 'Done';

  static const navDevices = 'Devices';
  static const navThisMac = 'This Mac';
  static const navSettings = 'Settings';
  static const remoteDesktop = 'Remote desktop';
  static const thisMacShared = 'This Mac is being shared';

  static const yourDevices = 'Your devices';
  static const scanningNetwork = 'Scanning the network';
  static String devicesFoundNearby(int count) => '$count devices found nearby';
  static String deviceSummary(int total, int online) =>
      '$total devices · $online online';
  static const connectOtherNetwork = 'Connect to a device on another network';
  static const connectOtherNetworkDetail =
      'Away from home or on cellular — via QR or identity, end-to-end encrypted';
  static const foundNearby = 'Found nearby';
  static const tapToPair = 'Tap to pair';
  static const savedDevices = 'Saved devices';
  static const filterAll = 'All';
  static const filterOnline = 'Online';
  static const noDevicesInFilter = 'No devices in this filter.';
  static const showAllDevices = 'Show all devices';
  static const online = 'Online';
  static const active = 'Active';
  static const localNetwork = 'local network';
  static const readyLocalNetwork = 'Ready · Local network';
  static const nearbyNotPaired = 'Nearby · not paired';
  static const overInternet = 'Over the internet';
  static const offline = 'Offline';
  static const forgetDevice = 'Forget device';
  static const forgetDeviceTitle = 'Forget this device?';
  static String forgetDeviceMessage(String name) =>
      'The pairing with $name will be removed. Reconnecting requires a new pairing code on the other device.';
  static const rifloStarting = 'Riflo is starting…';
  static const rifloCouldNotStart = 'Riflo could not start';
  static const searchingForDevices = 'Searching for devices';
  static const emptyLibraryHint =
      'Open Riflo on the computer you want to control and enable remote access. If you are on the same network it will appear here automatically.';
  static const emptyStep1 = 'On the computer, open Riflo › Remote access';
  static const emptyStep2 = 'Show the pairing code';
  static const emptyStep3 = 'Tap the device here and enter the code';
  static const sharingPromptTitle = 'Control this Mac from your iPhone';
  static const sharingPromptDetail =
      'Remote access is off — iPhones and other devices cannot see this Mac. When you turn it on, only paired devices can connect.';
  static const turnOnRemoteAccess = 'Turn on remote access';

  static String pairWith(String name) => 'Pair with $name';
  static const pairingInstructions =
      'Enter the 6-digit pairing code shown in Riflo on that device.';
  static const wrongOrExpiredCode =
      'Wrong or expired code. Enter the current code shown on the other device.';
  static const deviceUnreachable =
      'The device could not be reached. Make sure you are on the same network and Riflo is open.';
  static const pairingFailed = 'Pairing failed.';
  static const paired = 'Paired';
  static const connectRemoteDevice = 'Connect to a remote device';
  static const connectRemoteDetail =
      'For devices on other networks — end-to-end encrypted';
  static const remoteIdentityHelp =
      'Paste the device identity shown in Riflo on the other computer. On the first connection also enter the pairing code shown there; later connections do not need a code.';
  static const deviceIdentityLabel = 'Device identity (64 characters)';
  static const pairingCodeLabel = 'Pairing code';

  static const thisMac = 'This Mac';
  static String devicesConnected(int count) => '$count devices connected';
  static const remoteAccessOff = 'Remote access is off';
  static const readyForConnections = 'Ready for connections';
  static const remoteAccess = 'Remote access';
  static const controlledRemotely =
      'This Mac is currently being controlled remotely';
  static const disconnectAll = 'Disconnect all';
  static const addNewDevice = 'Add a new device';
  static const addNewDeviceDetail =
      'Open Riflo on an iPhone, iPad or another Mac, tap this Mac and enter the code. Each device pairs once.';
  static const pairingCodeRenewal =
      'The code is single-use; it renews when used or after 2 minutes.';
  static const showPairingCode = 'Show pairing code';
  static const connectFromOtherNetwork = 'Connecting from another network';
  static const internetAccessDetail =
      'End-to-end encrypted connection over the internet. If a direct connection cannot be established, an encrypted relay is used; the relay cannot see the content.';
  static const remoteIdentityInstructions =
      'On the other device: Riflo › Connect to a remote device › paste this identity. If you have not paired before, also enter the code above.';
  static const devicesCanConnect = 'Devices that can connect to this Mac';
  static const unnamedDevice = 'Unnamed device';
  static const removeAccess = 'Remove access';
  static const options = 'Options';
  static const startAtBoot = 'Start Riflo when the Mac boots';
  static const startAtBootDetail =
      'Remote access turns itself on even after the Mac restarts.';
  static const askApproval = 'Ask for approval on every connection';
  static const askApprovalDetail =
      'Even paired devices wait for approval here before connecting.';
  static const lockOnSessionEnd = 'Lock the screen when the session ends';
  static const blankDuringSessions = 'Blank the screen during sessions';
  static const blankDuringSessionsDetail =
      "The remote client keeps seeing the desktop; this Mac's screen shows only black";
  static const keepAwake = 'Keep the Mac awake';
  static const keepAwakeDetail =
      'While remote access is on, the Mac does not sleep when idle; required for internet connections. The display still turns off.';
  static const deviceIdentity = 'Device identity';
  static const identityWhenEnabled = 'Created when remote access turns on';

  static const settings = 'Settings';
  static const language = 'Language';
  static const appLanguage = 'App language';
  static const system = 'System';
  static const session = 'Session';
  static const shareClipboard = 'Share clipboard';
  static const shareClipboardDetail =
      'Text and images you copy are sent to the remote device.';
  static const network = 'Network';
  static const lanOnlyDetail =
      'When on, connections over the internet are disabled. The change takes effect after restarting the app.';
  static const lanOnly = 'Local network only';
  static const thisDevice = 'This device';
  static const identitySecurityDetail =
      'End-to-end encrypted. Only paired devices can connect; pairing is done once per device.';
  static const noIdentityYet = 'No identity yet';
  static const pairedDevices = 'Paired devices';
  static const noPairedDevices = 'No paired devices yet.';
  static const forgetClosesSession =
      'Active sessions with a forgotten device are closed.';
  static const pairedDevicesHint =
      'Show the pairing code on the other device, then tap it in the list.';
  static String forgetDeviceMessageSession(String name) =>
      'The pairing with $name will be removed and any active session will close. Reconnecting requires a new pairing code on the other device.';

  static const connectingTo = 'Connecting to';
  static const waitingForVideo = 'Waiting for video…';
  static const connectionFailed = 'Connection failed';
  static const tryAgain = 'Try again';

  // --- Faz 3 slice B: session chrome / monitor / chat ---
  static const disconnect = 'Disconnect';
  static const reconnecting = 'Reconnecting…';
  static String reconnectAttempt(int attempt) =>
      'Attempt $attempt/4 · a network change or brief interruption is possible';
  static const connectionLost = 'Connection lost.';
  static const monitorAll = 'All';
  static const monitorScreen = 'Display';
  static const quality = 'Quality';
  static const qualitySmooth = 'Smooth';
  static const qualityBalanced = 'Balanced';
  static const qualitySharp = 'Sharp';
  static const qualitySmoothHint = 'Up to 8 Mb/s';
  static const qualityBalancedHint = 'Up to 20 Mb/s · 60 fps';
  static const qualitySharpHint = 'Unlimited bitrate · 30 fps';
  static const chat = 'Chat';
  static const chatEmptyTitle = 'Chat with the remote side';
  static const chatEmptyDetail = 'Messages travel end-to-end encrypted.';
  static const chatMessagePlaceholder = 'Message';
  static const chatSend = 'Send';
  static const chatSendFailed = 'Could not send';
  static const connectionDetails = 'Connection details';
  static const connection = 'Connection';
  static const pathLabel = 'Path';
  static const frameRate = 'Frame rate';
  static const resolution = 'Resolution';
  static const networkLatency = 'Network latency';
  static const audioOn = 'On';
  static const audio = 'Audio';
  static const bitrate = 'Bitrate';
  static const localNetworkPath = 'Local network';
  static const internetPath = 'Internet';
}
