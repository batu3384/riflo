import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import Observation
import RifloCore
import RifloKit
import RifloMedia
import ServiceManagement

/// "Bu Mac": uzaktan erişim (host) durumu. Pencere kapalıyken de yaşar —
/// menü çubuğu ve açılışta otomatik başlatma bu nesne üzerinden çalışır.
@Observable
@MainActor
final class HostService {
    struct Approval: Identifiable {
        let id: UInt32
        let deviceName: String
    }

    struct FileOffer: Identifiable {
        let id: UInt32
        let name: String
        let size: UInt64
        let session: RifloSession
    }

    private(set) var running = false
    private(set) var peerId = ""
    private(set) var error: String?
    private(set) var pairingCode: String?
    private(set) var pairingQr: String?
    private(set) var activeSessions = 0
    private(set) var pendingApproval: Approval?
    private(set) var pendingFile: FileOffer?
    private(set) var clients: [TrustedPeer] = []
    private(set) var screenRecordingGranted = CGPreflightScreenCaptureAccess()
    private(set) var accessibilityGranted = AXIsProcessTrusted()
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled

    let deviceName = Host.current().localizedName ?? "Mac"
    private var controller: HostController?
    private var pollTask: Task<Void, Never>?
    private var pairingTask: Task<Void, Never>?
    private let preferences = Preferences.shared
    private var sleepAssertion: IOPMAssertionID = 0
    var onPrompt: () -> Void = {}
    /// Host kimliği belli olunca (her başlatmada) — kendi Mac'imizi listeden gizlemek için.
    var onPeerId: (String) -> Void = { _ in }

    var permissionsReady: Bool { screenRecordingGranted && accessibilityGranted }

    var statusText: String {
        if !running { return L10n.s("Uzaktan erişim kapalı") }
        if activeSessions > 0 { return L10n.f("%d cihaz bağlı", activeSessions) }
        if !permissionsReady { return L10n.s("İzin bekleniyor") }
        return L10n.s("Bağlantılara hazır")
    }

    var menuBarSymbol: String {
        activeSessions > 0 ? "display.trianglebadge.exclamationmark" : (running ? "display.2" : "display")
    }

    /// Açılışta: tercih açıksa host kendiliğinden başlar (Mac mini senaryosu).
    func bootstrap() {
        refreshPermissions()
        if preferences.sharingEnabled { start() }
        startPolling()
    }

    func setEnabled(_ enabled: Bool) {
        preferences.sharingEnabled = enabled
        enabled ? start() : stop()
    }

    private func start() {
        guard controller == nil else { return }
        let host = HostController()
        do {
            controller = host
            try host.start(service: self, approvalHandler: approvalHandler(for: host))
            peerId = host.peerId
            onPeerId(peerId)
            running = true
            error = nil
            updateSleepAssertion()
            refreshClients()
        } catch {
            controller = nil
            self.error = L10n.f("Uzaktan erişim başlatılamadı: %@", error.localizedDescription)
            running = false
        }
    }

    private func stop() {
        endPairing()
        controller?.stop()
        controller = nil
        running = false
        updateSleepAssertion()
        activeSessions = 0
        pendingApproval = nil
        approvalQueue.removeAll()
    }

    // MARK: Uyku

    /// Uzaktan erişim açıkken Mac boşta uykuya geçmesin: uyuyan Mac'e internetten
    /// ulaşılamaz. Ekranın kapanmasına izin verilir (enerji ve gizlilik).
    func updateSleepAssertion() {
        let want = running && preferences.preventSleep
        if want, sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Riflo uzaktan erişim açık" as CFString, &sleepAssertion)
        } else if !want, sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }

    // MARK: Onay

    private func approvalHandler(for host: HostController) -> @Sendable (String, UInt32) -> Void {
        { [weak self, weak host] peerHex, requestId in
            Task { @MainActor [weak self, weak host] in
                guard let self, let host, self.controller === host else { return }
                let name = host.handleTrustedPeers.first { $0.id == peerHex }?.name
                let approval = Approval(id: requestId, deviceName: name.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.s("Bilinmeyen cihaz"))
                // aynı anda ikinci istek gelirse ilki ezilmesin: sıraya alınır
                if self.pendingApproval == nil { self.pendingApproval = approval } else { self.approvalQueue.append(approval) }
                self.onPrompt()
                // çekirdek 30 sn sonra isteği reddeder; panel ölü soruyla açık kalmasın
                Task { [weak self, weak host] in
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, let host, self.controller === host else { return }
                    self.approvalQueue.removeAll { $0.id == requestId }
                    if self.pendingApproval?.id == requestId { self.advanceApproval() }
                }
            }
        }
    }

    func resolveApproval(_ allow: Bool, requestId: UInt32) {
        guard let pending = pendingApproval, pending.id == requestId else { return }
        controller?.resolveApproval(pending.id, approved: allow)
        advanceApproval()
    }

    private var approvalQueue: [Approval] = []

    private func advanceApproval() {
        pendingApproval = approvalQueue.isEmpty ? nil : approvalQueue.removeFirst()
    }

    // MARK: Sohbet

    /// Oturumdaki cihazla yazışma — menü çubuğundaki panel besler.
    @Observable
    final class ChatStore {
        private(set) var messages: [ChatMessageItem] = []
        private(set) var unread = 0
        var send: ((String) -> Void)?

        func receive(_ text: String) {
            messages.append(ChatMessageItem(text: text, fromMe: false))
            unread += 1
            if messages.count > 200 { messages.removeFirst(messages.count - 200) }
        }

        func appendSent(_ text: String) {
            messages.append(ChatMessageItem(text: text, fromMe: true))
        }

        func markRead() { unread = 0 }
        func reset() { messages = []; unread = 0; send = nil }
    }

    let chat = ChatStore()

    func receiveChat(_ text: String) {
        chat.receive(text)
        onPrompt()
    }

    // MARK: Dosya

    func receiveFileOffer(_ offer: RifloSession.IncomingFileOffer, session: RifloSession) {
        pendingFile = FileOffer(id: offer.transferId, name: offer.name, size: offer.size, session: session)
        onPrompt()
    }

    func resolveFile(_ accept: Bool) {
        guard let offer = pendingFile else { return }
        pendingFile = nil
        guard accept, let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            try? offer.session.rejectFile(transferId: offer.id)
            return
        }
        let safe = FileNames.sanitized(offer.name)
        var dest = downloads.appendingPathComponent(safe)
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = (safe as NSString).deletingPathExtension
            let ext = (safe as NSString).pathExtension
            dest = downloads.appendingPathComponent(ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)")
            counter += 1
        }
        try? offer.session.acceptFile(transferId: offer.id, destPath: dest.path)
    }

    // MARK: Eşleştirme

    /// Yeni cihaz eklemek için tek kullanımlık kod. Kod kullanılınca ya da süresi
    /// dolunca yenisi üretilir; ekranda hiçbir zaman geçersiz kod kalmaz.
    func beginPairing() {
        guard running, let controller else { return }
        if controller.pairingPinStatus() == .exhausted {
            pairingCode = nil
            pairingQr = nil
            error = L10n.s("Çok fazla yanlış deneme. Bu pencere bitene kadar yeni kod yok.")
            return
        }
        do {
            let pin = try controller.beginPairing()
            pairingCode = pin
            pairingQr = controller.pairingQrPayload(pin: pin)
        } catch {
            self.error = L10n.s("Eşleştirme kodu üretilemedi.")
            return
        }
        pairingTask?.cancel()
        pairingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, let controller = self.controller, self.pairingCode != nil else { return }
                self.refreshClients()
                if controller.pairingPinStatus() == .exhausted {
                    self.pairingCode = nil
                    self.pairingQr = nil
                    self.error = L10n.s("Çok fazla yanlış deneme. Bu pencere bitene kadar yeni kod yok.")
                    return
                }
                guard controller.pairingPinStatus() != .valid, let fresh = try? controller.beginPairing() else { continue }
                self.pairingCode = fresh
                self.pairingQr = controller.pairingQrPayload(pin: fresh)
            }
        }
    }

    func endPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        controller?.endPairing()
        pairingCode = nil
        pairingQr = nil
    }

    // MARK: Erişebilen cihazlar

    func refreshClients() {
        clients = controller?.handleTrustedPeers ?? []
    }

    func setPeerUnattended(_ peer: TrustedPeer, enabled: Bool) {
        do {
            try controller?.setPeerUnattended(peer.id, enabled: enabled)
        } catch {
            self.error = L10n.s("Erişim tercihi kaydedilemedi.")
        }
        refreshClients()
    }

    /// Erişimi kaldırılan cihaz açık oturumda kalmasın: yalnızca o cihazın oturumu
    /// kesilir — diğer bağlı cihazlar etkilenmez.
    func revoke(_ peer: TrustedPeer) {
        try? controller?.revokePeer(peer.id)
        if activeSessions > 0 {
            _ = controller?.terminatePeer(peer.id)
            activeSessions = controller?.activeSessionCount ?? 0
        }
        refreshClients()
    }

    func disconnectAll() {
        _ = controller?.terminateAllSessions()
        activeSessions = 0
    }

    // MARK: Oturum olayları (HostController'dan)

    func reportError(_ message: String) {
        error = message
    }

    func clearError() {
        error = nil
    }

    func sessionEnded() {
        refreshActive()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.refreshActive()
            }
        }
    }

    private func refreshActive() {
        let previous = activeSessions
        activeSessions = controller?.activeSessionCount ?? 0
        if previous > 0, activeSessions == 0, preferences.lockOnSessionEnd {
            Self.lockScreen()
        }
    }

    private static func lockScreen() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession")
        task.arguments = ["-suspend"]
        try? task.run()
    }

    // MARK: İzinler

    func refreshPermissions() {
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        accessibilityGranted = AXIsProcessTrusted()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
        refreshPermissions()
    }

    func requestAccessibility() {
        let prompted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if !prompted { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") }
        refreshPermissions()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = L10n.s("Oturum açılışı ayarlanamadı. Uygulamayı Uygulamalar klasörüne taşıyıp tekrar deneyin.")
        }
        refreshPermissions()
    }

    private func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}
