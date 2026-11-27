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
        let matched = await scWindowsForShield()
        if matched.count != windows.count {
            // Eşlenmeyen kalkan yakalanır ve istemci siyah görür. Karartmayı kapat.
            hide()
            return []
        }
        return matched
    }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    /// Kalkan pencerelerinin SCWindow karşılıkları — windowNumber üzerinden eşlenir.
    /// Pencere sunucusu güncellemesi asenkron: yeni pencere shareable content'e hemen
    /// düşmeyebilir; eksik kalırsa istemci siyah görür. Kısa denemelerle tam eşleme beklenir.
    private func scWindowsForShield() async -> [SCWindow] {
        let numbers = Set(windows.map { $0.windowNumber })
        for attempt in 0..<10 {
            if let content = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false
            ) {
                let matches = content.windows.filter { numbers.contains(Int($0.windowID)) }
                if matches.count == numbers.count { return matches }
            }
            if attempt < 9 { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return []
    }
}
