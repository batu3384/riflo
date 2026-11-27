#if os(macOS)
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// Oturum açıkken uyuyan ekranı açar ve kilit durumunu okur.
/// Giriş penceresinden önce (kullanıcı oturumu yokken) çalışmaz: süreç zaten o oturumdadır.
public enum DisplayWake {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var activityID: IOPMAssertionID = 0
        var displayAssertion: IOPMAssertionID = 0
        var lastWake: ContinuousClock.Instant?
    }

    private static let state = State()

    /// Ekranı açar. Sık kare boşluklarında bir saniyede bir kez çağrılır.
    @discardableResult
    public static func wake() -> Bool {
        state.lock.lock()
        let now = ContinuousClock.now
        if let lastWake = state.lastWake, now - lastWake < .seconds(1) {
            state.lock.unlock()
            return true
        }
        state.lastWake = now
        var identifier = state.activityID
        state.lock.unlock()
        let status = IOPMAssertionDeclareUserActivity(
            "Riflo uzak oturum" as CFString,
            kIOPMUserActiveRemote,
            &identifier
        )
        state.lock.lock()
        state.activityID = identifier
        state.lock.unlock()
        return status == kIOReturnSuccess
    }

    /// Bağlı oturum varken ekranın kendiliğinden kapanmasını erteler.
    @discardableResult
    public static func holdDisplay() -> Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        guard state.displayAssertion == 0 else { return true }
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Riflo uzak oturum" as CFString,
            &state.displayAssertion
        )
        if status != kIOReturnSuccess {
            state.displayAssertion = 0
            return false
        }
        return true
    }

    public static func releaseDisplay() {
        state.lock.lock()
        defer { state.lock.unlock() }
        guard state.displayAssertion != 0 else { return }
        IOPMAssertionRelease(state.displayAssertion)
        state.displayAssertion = 0
    }

    /// Oturum açıkken kilit ekranı. Anahtar yoksa kilitli değil sayılır.
    public static var screenIsLocked: Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["kCGSSessionScreenIsLocked"] as? Bool)
            ?? (dict["CGSSessionScreenIsLocked"] as? Bool)
            ?? false
    }
}
#endif
