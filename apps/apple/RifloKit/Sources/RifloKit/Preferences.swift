import Foundation
import Observation

/// Kalıcı kullanıcı tercihleri — tek kaynak, iki platformda aynı anahtarlar.
@Observable
@MainActor
public final class Preferences {
    public static let shared = Preferences()
    private let defaults = UserDefaults.standard

    /// Bu cihaza (host) her bağlantıda kullanıcı onayı istenir.
    public var requireApproval: Bool {
        didSet { defaults.set(requireApproval, forKey: Keys.requireApproval) }
    }
    /// Yalnızca yerel ağ — relay/internet kapalı. Çekirdek yeniden başlatılınca uygulanır.
    public var lanOnly: Bool {
        didSet { defaults.set(lanOnly, forKey: Keys.lanOnly) }
    }
    /// Uzak oturum bitince host ekranı kilitlenir.
    public var lockOnSessionEnd: Bool {
        didSet { defaults.set(lockOnSessionEnd, forKey: Keys.lockOnSessionEnd) }
    }
    /// Bu Mac'e uzaktan erişim — uygulama açılınca host otomatik başlar.
    public var sharingEnabled: Bool {
        didSet { defaults.set(sharingEnabled, forKey: Keys.sharingEnabled) }
    }
    /// Uzaktan erişim açıkken Mac boşta uyumaz (internetten erişim için gerekli).
    public var preventSleep: Bool {
        didSet { defaults.set(preventSleep, forKey: Keys.preventSleep) }
    }
    /// iOS işaretçi modu: true = dokunduğun yere tıkla, false = trackpad.
    public var directTouch: Bool {
        didSet { defaults.set(directTouch, forKey: Keys.directTouch) }
    }
    /// Oturum sırasında host ekranı karartılır — uzak istemci her şeyi görür,
    /// odadaki biri yalnızca siyah ekran görür (Jump Desktop Privacy Mode karşılığı).
    public var privacyBlanking: Bool {
        didSet { defaults.set(privacyBlanking, forKey: Keys.privacyBlanking) }
    }
    /// Pano senkronu (iki yönlü metin).
    public var clipboardSync: Bool {
        didSet { defaults.set(clipboardSync, forKey: Keys.clipboardSync) }
    }

    private enum Keys {
        static let requireApproval = "riflo.requireApproval"
        static let lanOnly = "riflo.lanOnly"
        static let lockOnSessionEnd = "riflo.lockOnSessionEnd"
        static let storePreviews = "riflo.storeSessionPreviews"
        static let sharingEnabled = "riflo.sharingEnabled"
        static let clipboardSync = "riflo.clipboardSync"
        static let preventSleep = "riflo.preventSleep"
        static let directTouch = "riflo.directTouch"
        static let privacyBlanking = "riflo.privacyBlanking"
    }

    private init() {
        requireApproval = defaults.bool(forKey: Keys.requireApproval)
        lanOnly = defaults.bool(forKey: Keys.lanOnly)
        lockOnSessionEnd = defaults.bool(forKey: Keys.lockOnSessionEnd)
        // ekran önizlemeleri kaldırıldı: eski sürümlerin kaydettiği kareler silinir
        PreviewStore.removeAll()
        sharingEnabled = defaults.bool(forKey: Keys.sharingEnabled)
        clipboardSync = defaults.object(forKey: Keys.clipboardSync) as? Bool ?? true
        preventSleep = defaults.object(forKey: Keys.preventSleep) as? Bool ?? true
        directTouch = defaults.object(forKey: Keys.directTouch) as? Bool ?? true
        privacyBlanking = defaults.bool(forKey: Keys.privacyBlanking)
    }
}
