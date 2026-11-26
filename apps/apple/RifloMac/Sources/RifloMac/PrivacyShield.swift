import AppKit
import ScreenCaptureKit

/// Gizlilik kalkanı: oturum sırasında fiziksel ekranı siyah pencerelerle örter.
/// Pencereler yakalama filtresinden hariç tutulduğu için uzak istemci gerçek masaüstünü
/// görmeye devam eder — odadaki biri yalnızca siyah ekran görür.
/// Fare tıklamaları kalkanda kalır (alttaki uygulamalara geçmez). Klavye engelleme
/// kapsam dışı: gerçek girdi engellemesi için event tap gerekir (ayrı faz).
@MainActor
final class PrivacyShield {
    private var windows: [NSWindow] = []

    var isActive: Bool { !windows.isEmpty }

    /// Kalkan pencerelerini gösterir ve yakalamadan hariç tutulacak SCWindow'ları döner.
    func show() async -> [SCWindow] {
        hide()
        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.backgroundColor = .black
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.isOpaque = true
            window.hasShadow = false
            // tıklamalar alttaki masaüstüne geçmesin — passthrough DEĞİL
            window.ignoresMouseEvents = false
            window.orderFrontRegardless()
            windows.append(window)
        }
        return await scWindowsForShield()
    }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    /// Kalkan pencerelerinin SCWindow karşılıkları — windowNumber üzerinden eşlenir.
    private func scWindowsForShield() async -> [SCWindow] {
        let numbers = Set(windows.map { $0.windowNumber })
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: false
        ) else { return [] }
        return content.windows.filter { numbers.contains(Int($0.windowID)) }
    }
}
