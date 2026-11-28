#if os(macOS)
import ApplicationServices
import CoreGraphics
import Foundation

public enum InputInjectionError: Error {
    case accessibilityPermissionMissing
    case postEventPermissionMissing
    case eventCreationFailed
}

public final class InputInjector: @unchecked Sendable {
    public init() {}

    public static func accessibilityPermissionGranted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPermission() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Kilit ekranı oturum katmanındaki olayları yutar. HID katmanı parola alanına ve tıklamaya ulaşır.
    public static func deliveryTap(screenLocked: Bool) -> CGEventTapLocation {
        screenLocked ? .cghidEventTap : .cgSessionEventTap
    }

    private func post(_ event: CGEvent) {
        event.post(tap: Self.deliveryTap(screenLocked: DisplayWake.screenIsLocked))
    }

    // Enjeksiyon durumu: tek bir host oturumunun event sırasıyla güncellenir.
    // Basılı tuş ve modifier'lar izlenmezse sürükleme `mouseMoved` olarak gider
    // (pencere taşınamaz, metin seçilemez) ve Shift/Cmd sonraki event'lere yansımaz.
    private let stateLock = NSLock()
    private var pressedButton: UInt8?
    private var modifierFlags: CGEventFlags = []
    private var lastClickTime: TimeInterval = 0
    private var lastClickButton: UInt8 = 255
    private var lastClickPoint: CGPoint = .zero
    private var clickCount: Int64 = 1
    /// Son enjekte edilen imleç noktası. CGEvent.post asenkron: WindowServer henüz
    /// işlemeden yapılan read-back eski konumu döndürür — tık imlecin önceki yerine
    /// düşüyordu. Enjeksiyon zincirinde kendi yazdığımız nokta tek güvenilir kaynak.
    private var lastInjectedPoint: CGPoint?
    /// Yakalanan ekranın global (top-left orijinli) sınırları — mutlak koordinatlar ve
    /// göreli hareketin sınırlanması buna göre yapılır; varsayılan ana ekran.
    private var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())
    private var spanPlacements: [SpanPlacement] = []
    /// TCC sorgusunu 120 Hz fare akışında her event'e yapmamak için kısa önbellek;
    /// izin sonradan verilirse en çok ~1 sn içinde enjeksiyon kendiliğinden döner.
    private var permissionCheckedAt = Date.distantPast
    private var cachedAccessibilityGranted = false
    private var cachedPostEventGranted = false

    public func setTargetDisplay(_ displayId: CGDirectDisplayID) {
        stateLock.lock()
        displayBounds = CGDisplayBounds(displayId)
        spanPlacements = []
        stateLock.unlock()
    }

    public func setSpan(_ placements: [SpanPlacement]) {
        stateLock.lock()
        spanPlacements = placements
        stateLock.unlock()
    }

    private static func modifierFlag(forHIDUsage usage: UInt32) -> CGEventFlags? {
        switch usage {
        case 0xE0, 0xE4: .maskControl
        case 0xE1, 0xE5: .maskShift
        case 0xE2, 0xE6: .maskAlternate
        case 0xE3, 0xE7: .maskCommand
        default: nil
        }
    }

    /// CGEvent.post hata döndürmez; teslim edilememenin tek ölçülebilir önkoşulu
    /// Accessibility + PostEvent TCC durumudur. İzin yoksa çağıran ilk hatada
    /// kullanıcıya/log'a bir kez yüzeyler — event'ler sessizce yutulmaz.
    private func requireInjectionPermission() throws {
        stateLock.lock()
        let checkedAt = permissionCheckedAt
        let cachedAccessibility = cachedAccessibilityGranted
        let cachedPostEvent = cachedPostEventGranted
        stateLock.unlock()
        let fresh: (accessibility: Bool, postEvent: Bool)
        if Date().timeIntervalSince(checkedAt) < 1.0 {
            fresh = (cachedAccessibility, cachedPostEvent)
        } else {
            fresh = (AXIsProcessTrusted(), CGPreflightPostEventAccess())
            stateLock.lock()
            permissionCheckedAt = Date()
            cachedAccessibilityGranted = fresh.accessibility
            cachedPostEventGranted = fresh.postEvent
            stateLock.unlock()
        }
        if !fresh.accessibility { throw InputInjectionError.accessibilityPermissionMissing }
        if !fresh.postEvent { throw InputInjectionError.postEventPermissionMissing }
    }

    /// riflo_protocol::UNICODE_KEY_FLAG — kod noktası taşıyan metin tuşu.
    public static let unicodeKeyFlag: UInt32 = 0x8000_0000

    public func injectKey(hidUsage: UInt32, down: Bool) throws {
        try requireInjectionPermission()
        if hidUsage & Self.unicodeKeyFlag != 0 {
            // karakter, bu Mac'in klavye düzeninden bağımsız basılır (ı ş ğ @ { } …)
            guard down, let scalar = Unicode.Scalar(hidUsage & ~Self.unicodeKeyFlag) else { return }
            var units = Array(String(Character(scalar)).utf16)
            for keyDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown) else {
                    throw InputInjectionError.eventCreationFailed
                }
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                post(event)
            }
            return
        }
        guard let macKeyCode = macVirtualKeyCode(forHIDUsage: hidUsage) else { return }
        stateLock.lock()
        if let flag = Self.modifierFlag(forHIDUsage: hidUsage) {
            if down { modifierFlags.insert(flag) } else { modifierFlags.remove(flag) }
        }
        let flags = modifierFlags
        stateLock.unlock()
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: macKeyCode, keyDown: down) else {
            throw InputInjectionError.eventCreationFailed
        }
        event.flags = flags
        post(event)
    }

    private static func currentLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Enjeksiyonla bilinen son imleç noktası; hiç hareket gelmediyse read-back'e düşer.
    private func currentPoint() -> CGPoint {
        stateLock.lock()
        let injected = lastInjectedPoint
        stateLock.unlock()
        return injected ?? Self.currentLocation()
    }

    private func postMove(to point: CGPoint) throws {
        stateLock.lock()
        let button = pressedButton
        let flags = modifierFlags
        lastInjectedPoint = point
        stateLock.unlock()
        let (type, cgButton): (CGEventType, CGMouseButton) = switch button {
        case 0: (.leftMouseDragged, .left)
        case 1: (.rightMouseDragged, .right)
        case .some: (.otherMouseDragged, .center)
        case nil: (.mouseMoved, .left)
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputInjectionError.eventCreationFailed
        }
        event.flags = flags
        post(event)
    }

    /// x/y 0…65535 — yakalanan ekranın tamamına normalize.
    public func injectMouseMoveAbsolute(x: Int32, y: Int32) throws {
        try requireInjectionPermission()
        stateLock.lock()
        let bounds = displayBounds
        let span = spanPlacements
        stateLock.unlock()
        let point = SpanMap.screenPoint(x: x, y: y, placements: span)
            ?? CGPoint(x: bounds.minX + CGFloat(x) / 65535.0 * bounds.width,
                       y: bounds.minY + CGFloat(y) / 65535.0 * bounds.height)
        try postMove(to: point)
    }

    public func injectMouseMoveRelative(dx: Int32, dy: Int32) throws {
        try requireInjectionPermission()
        stateLock.lock()
        let bounds = displayBounds
        stateLock.unlock()
        // `.zero` konumla post edilen event imleci sol üst köşeye ışınlıyordu:
        // yeni konum mevcut konum + delta olarak hesaplanır ve ekranda tutulur.
        // read-back yerine son enjekte nokta kullanılır — art arda hareketlerde
        // WindowServer gecikmesi delta'ların birbirini ezmesine yol açıyordu
        let current = currentPoint()
        let point = CGPoint(x: min(max(current.x + CGFloat(dx), bounds.minX), bounds.maxX - 1),
                            y: min(max(current.y + CGFloat(dy), bounds.minY), bounds.maxY - 1))
        try postMove(to: point)
    }

    /// button: 0 sol, 1 sağ, 2 orta (protokol sözleşmesi, Windows host ile aynı).
    public func injectMouseButton(button: UInt8, down: Bool) throws {
        try requireInjectionPermission()
        // click hemen önceki move'un hedefine düşmeli — read-back asenkron post
        // yüzünden eski konumu döndürdüğü için tık imlecin gerisine gidiyordu
        let point = currentPoint()
        let (cgButton, downType, upType): (CGMouseButton, CGEventType, CGEventType) = switch button {
        case 1: (.right, .rightMouseDown, .rightMouseUp)
        case 2: (.center, .otherMouseDown, .otherMouseUp)
        default: (.left, .leftMouseDown, .leftMouseUp)
        }
        stateLock.lock()
        if down {
            // macOS çift tıkı event'teki tık sayısından tanır; sayılmazsa çift tık hiç oluşmaz
            let now = ProcessInfo.processInfo.systemUptime
            let near = hypot(point.x - lastClickPoint.x, point.y - lastClickPoint.y) < 6
            clickCount = (button == lastClickButton && near && now - lastClickTime < 0.4) ? clickCount + 1 : 1
            lastClickTime = now
            lastClickButton = button
            lastClickPoint = point
            pressedButton = button
        } else if pressedButton == button {
            pressedButton = nil
        }
        let count = clickCount
        let flags = modifierFlags
        stateLock.unlock()
        guard let event = CGEvent(mouseEventSource: nil, mouseType: down ? downType : upType, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputInjectionError.eventCreationFailed
        }
        if button >= 3 {
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        }
        event.setIntegerValueField(.mouseEventClickState, value: count)
        event.flags = flags
        post(event)
    }

    /// Oturum bitince basılı kalan tuş/modifier bırakılır — kopan bağlantı host'ta
    /// "Cmd basılı" ya da "sol tuş basılı" bırakmamalı.
    public func releaseAll() {
        stateLock.lock()
        let button = pressedButton
        let flags = modifierFlags
        pressedButton = nil
        modifierFlags = []
        stateLock.unlock()
        if let button { try? injectMouseButton(button: button, down: false) }
        let modifierUsages: [(CGEventFlags, UInt32)] = [(.maskCommand, 0xE3), (.maskShift, 0xE1), (.maskAlternate, 0xE2), (.maskControl, 0xE0)]
        for (flag, usage) in modifierUsages where flags.contains(flag) {
            try? injectKey(hidUsage: usage, down: false)
        }
    }

    public func injectScroll(dx: Int16, dy: Int16) throws {
        try requireInjectionPermission()
        // protokol birimi: satırın 1/10'u (≈1 pt) — piksel kaydırması trackpad gibi akıcı
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) else {
            throw InputInjectionError.eventCreationFailed
        }
        post(event)
    }
}

func macVirtualKeyCode(forHIDUsage usage: UInt32) -> UInt16? {
    switch usage {
    case 0x04...0x1D:
        let map: [UInt16] = [0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E, 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06]
        return map[Int(usage - 0x04)]
    case 0x1E...0x27:
        let map: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D]
        return map[Int(usage - 0x1E)]
    case 0x28: return 0x24
    case 0x29: return 0x35
    case 0x2A: return 0x33
    case 0x2B: return 0x30
    case 0x2C: return 0x31
    case 0x2D: return 0x1B
    case 0x2E: return 0x18
    case 0x2F: return 0x21
    case 0x30: return 0x1E
    case 0x31: return 0x2A
    // kVK_ANSI_Semicolon/Quote/Slash — 0x33/0x34 hiç maplenmemişti, 0x38 quote'un
    // keycode'una gidiyordu: uzak tarafta ; ' / yanlış/hiç basılmıyordu
    case 0x33: return 0x29
    case 0x34: return 0x27
    case 0x35: return 0x32
    case 0x36: return 0x2B
    case 0x37: return 0x2F
    case 0x38: return 0x2C
    case 0x39: return 0x29
    case 0x3A...0x45:
        let map: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]
        return map[Int(usage - 0x3A)]
    case 0x4C: return 0x77
    case 0x4F: return 0x7C
    case 0x50: return 0x7B
    case 0x51: return 0x7D
    case 0x52: return 0x7E
    case 0x53: return 0x43
    case 0x54: return 0x4B
    case 0x55: return 0x51
    case 0x56: return 0x7C
    case 0x57: return 0x4E
    case 0x58: return 0x45
    case 0x59: return 0x52
    case 0x5A: return 0x53
    case 0x5B: return 0x54
    case 0x5C: return 0x55
    case 0x5D: return 0x56
    case 0x5E: return 0x57
    case 0x5F: return 0x58
    case 0x60: return 0x59
    case 0x61: return 0x5B
    case 0x62: return 0x5C
    case 0x63: return 0x47
    case 0x64: return 0x47
    case 0x68: return 0x4C
    case 0x73: return 0x73
    case 0x74: return 0x74
    case 0x75: return 0x75
    case 0x76: return 0x76
    case 0xE0: return 0x3B
    case 0xE1: return 0x38
    case 0xE2: return 0x3A
    case 0xE3: return 0x37
    case 0xE4: return 0x3E
    case 0xE5: return 0x3D
    case 0xE6: return 0x3C
    case 0xE7: return 0x36
    default: return nil
    }
}

#endif
