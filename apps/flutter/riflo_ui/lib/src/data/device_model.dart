import 'package:material_ui/material_ui.dart';

import '../app/riflo_strings.dart';

enum DevicePlatform { mac, windows, iphone, ipad, linux, unknown }

String librarySummaryText({
  required int pairedCount,
  required int pairedOnlineCount,
  required int nearbyOnlineCount,
}) {
  if (pairedCount > 0) return S.deviceSummary(pairedCount, pairedOnlineCount);
  if (nearbyOnlineCount > 0) return S.devicesFoundNearby(nearbyOnlineCount);
  return S.scanningNetwork;
}

DevicePlatform parseDevicePlatform(String? txt, String name) {
  switch (txt) {
    case 'macos':
      return DevicePlatform.mac;
    case 'windows':
      return DevicePlatform.windows;
    case 'linux':
      return DevicePlatform.linux;
    case 'ios':
      return name.toLowerCase().contains('ipad')
          ? DevicePlatform.ipad
          : DevicePlatform.iphone;
  }
  final lower = name.toLowerCase();
  if (lower.contains('mac')) return DevicePlatform.mac;
  if (lower.contains('ipad')) return DevicePlatform.ipad;
  if (lower.contains('iphone')) return DevicePlatform.iphone;
  if (lower.contains('pc') ||
      lower.contains('windows') ||
      lower.contains('desktop-')) {
    return DevicePlatform.windows;
  }
  return DevicePlatform.unknown;
}

extension DevicePlatformX on DevicePlatform {
  /// Platform adlari iki dilde de ayni (ozel isim); yalnizca "bilinmeyen"
  /// genel etiketi dile bagli.
  String get label => switch (this) {
    DevicePlatform.mac => 'Mac',
    DevicePlatform.windows => 'Windows',
    DevicePlatform.iphone => 'iPhone',
    DevicePlatform.ipad => 'iPad',
    DevicePlatform.linux => 'Linux',
    DevicePlatform.unknown => S.computer,
  };

  IconData icon(String deviceName) {
    final lower = deviceName.toLowerCase();
    return switch (this) {
      DevicePlatform.mac =>
        lower.contains('macbook')
            ? Icons.laptop_mac
            : Icons.desktop_mac_outlined,
      DevicePlatform.windows => Icons.desktop_windows_outlined,
      DevicePlatform.iphone => Icons.phone_iphone_outlined,
      DevicePlatform.ipad => Icons.tablet_mac_outlined,
      DevicePlatform.linux => Icons.dns_outlined,
      DevicePlatform.unknown => Icons.monitor_outlined,
    };
  }
}

class RifloDevice {
  const RifloDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.isPaired,
    this.addresses = const [],
    this.pairedAtUnix = 0,
    this.lastUsedUnix = 0,
    this.canWake = false,
  });

  final String id;
  final String name;
  final DevicePlatform platform;
  final List<String> addresses;
  final bool isPaired;
  final int pairedAtUnix;
  final int lastUsedUnix;
  final bool canWake;

  bool get isOnline => addresses.isNotEmpty;

  String get displayName {
    final trimmed = name.trim();
    return trimmed.isEmpty ? platform.label : trimmed;
  }

  IconData get icon => platform.icon(name);

  String get statusText {
    if (isOnline) return isPaired ? S.localNetwork : S.nearbyNotPaired;
    if (lastUsedUnix > 0) return S.lastConnected(relativeTime(lastUsedUnix));
    return S.offline;
  }

  RifloDevice copyWith({
    String? name,
    DevicePlatform? platform,
    List<String>? addresses,
    bool? isPaired,
    int? pairedAtUnix,
    int? lastUsedUnix,
    bool? canWake,
  }) {
    return RifloDevice(
      id: id,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      addresses: addresses ?? this.addresses,
      isPaired: isPaired ?? this.isPaired,
      pairedAtUnix: pairedAtUnix ?? this.pairedAtUnix,
      lastUsedUnix: lastUsedUnix ?? this.lastUsedUnix,
      canWake: canWake ?? this.canWake,
    );
  }
}

/// Goreli zaman — apple RelativeDateTimeFormatter(tr/en) parity'si. Turkce
/// cogul ek gerektirmez; Ingilizce tekil/cogul ayrimi key dallanmasiyla.
String relativeTime(int unixSeconds) {
  final seconds = DateTime.now().millisecondsSinceEpoch ~/ 1000 - unixSeconds;
  if (seconds < 60) return S.justNow;
  final minutes = seconds ~/ 60;
  if (minutes < 60) return minutes == 1 ? S.minuteOne : S.minutesMany(minutes);
  final hours = minutes ~/ 60;
  if (hours < 24) return hours == 1 ? S.hourOne : S.hoursMany(hours);
  final days = hours ~/ 24;
  if (days < 30) return days == 1 ? S.dayOne : S.daysMany(days);
  final months = days ~/ 30;
  if (months < 12) return months == 1 ? S.monthOne : S.monthsMany(months);
  final years = months ~/ 12;
  return years == 1 ? S.yearOne : S.yearsMany(years);
}

class TrustedPeerInfo {
  const TrustedPeerInfo({
    required this.id,
    required this.name,
    required this.pairedAtUnix,
    required this.lastUsedUnix,
    required this.revoked,
    this.allowsWithoutApproval = false,
  });

  final String id;
  final String name;
  final int pairedAtUnix;
  final int lastUsedUnix;
  final bool revoked;
  final bool allowsWithoutApproval;
}

class LocalDeviceInfo {
  const LocalDeviceInfo({
    required this.peerId,
    required this.deviceName,
    required this.platform,
    required this.sharingEnabled,
    required this.activeSessions,
    required this.pairingStatus,
    required this.pairingPin,
  });

  final String peerId;
  final String deviceName;
  final String platform;
  final bool sharingEnabled;
  final int activeSessions;
  final String pairingStatus;
  final String pairingPin;

  LocalDeviceInfo copyWith({
    String? peerId,
    String? deviceName,
    String? platform,
    bool? sharingEnabled,
    int? activeSessions,
    String? pairingStatus,
    String? pairingPin,
  }) {
    return LocalDeviceInfo(
      peerId: peerId ?? this.peerId,
      deviceName: deviceName ?? this.deviceName,
      platform: platform ?? this.platform,
      sharingEnabled: sharingEnabled ?? this.sharingEnabled,
      activeSessions: activeSessions ?? this.activeSessions,
      pairingStatus: pairingStatus ?? this.pairingStatus,
      pairingPin: pairingPin ?? this.pairingPin,
    );
  }

  static const empty = LocalDeviceInfo(
    peerId: '',
    deviceName: '',
    platform: '',
    sharingEnabled: false,
    activeSessions: 0,
    pairingStatus: 'disarmed',
    pairingPin: '',
  );
}

class DiscoveryEvent {
  const DiscoveryEvent({
    required this.isFound,
    required this.peerId,
    this.browserReady = false,
    this.name = '',
    this.platformText = '',
    this.addresses = const [],
    this.macHex = '',
  });

  final bool isFound;
  final bool browserReady;
  final String peerId;
  final String name;
  final String platformText;
  final List<String> addresses;
  final String macHex;
}

class HostEvent {
  const HostEvent({
    required this.kind,
    required this.peerId,
    required this.name,
    this.text = '',
    this.approvalId = 0,
  });
  final String kind;
  final String peerId;
  final String name;

  /// Yalniz `chat` kind'inda uzak client'in mesaji; diger kind'lerde bos.
  final String text;

  /// `approval_request` icin rust tarafindaki bekleyen onay korelasyonu.
  final int approvalId;
}

class HostApprovalRequest {
  const HostApprovalRequest({
    required this.id,
    required this.peerId,
    required this.name,
  });
  final int id;
  final String peerId;
  final String name;
}

class HostSettingsInfo {
  const HostSettingsInfo({
    required this.sharingEnabled,
    required this.clipboardSync,
    required this.lanOnly,
    required this.requireApproval,
    required this.privacyShield,
    required this.keepAwake,
    required this.startAtBoot,
  });

  static const empty = HostSettingsInfo(
    sharingEnabled: false,
    clipboardSync: true,
    lanOnly: false,
    requireApproval: false,
    privacyShield: false,
    keepAwake: true,
    startAtBoot: false,
  );

  final bool sharingEnabled;
  final bool clipboardSync;
  final bool lanOnly;
  final bool requireApproval;
  final bool privacyShield;
  final bool keepAwake;
  final bool startAtBoot;
}

enum PairingErrorKind { wrongOrExpired, unreachable, unknown }

class PairingException implements Exception {
  const PairingException(this.kind, [this.message = '']);
  final PairingErrorKind kind;
  final String message;

  String get userMessage => switch (kind) {
    PairingErrorKind.wrongOrExpired => S.wrongOrExpiredCode,
    PairingErrorKind.unreachable => S.deviceUnreachable,
    PairingErrorKind.unknown => message.isEmpty ? S.pairingFailed : message,
  };
}
