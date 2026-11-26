#if os(macOS)
import ApplicationServices
import CoreGraphics
import Foundation

public enum InputInjectionError: Error {
    case accessibilityPermissionMissing
    case eventCreationFailed
    case screenLocked
}

public final class InputInjector: @unchecked Sendable {
    public init() {}

    public static func accessibilityPermissionGranted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPermission() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// SECURITY.md §9: ekran kilitliyken uzak input injection duraklatılır —
    /// kilit ekranına yazılan parola tuşları dahil hiçbir event enjekte edilmez.
    /// CGSession sözlüğünden okunur; anahtar yoksa kilitli değil sayılır.
    private static var screenIsLocked: Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["kCGSSessionScreenIsLocked"] as? Bool)
            ?? (dict["CGSSessionScreenIsLocked"] as? Bool)
            ?? false
    }

    private static func throwIfLocked() throws {
        if screenIsLocked {
            throw InputInjectionError.screenLocked
        }
    }

    public func injectKey(hidUsage: UInt32, down: Bool) throws {
        try Self.throwIfLocked()
        guard let macKeyCode = macVirtualKeyCode(forHIDUsage: hidUsage) else { return }
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: macKeyCode, keyDown: down) else {
            throw InputInjectionError.eventCreationFailed
        }
        event.post(tap: .cgSessionEventTap)
    }

    public func injectMouseMoveAbsolute(x: Int32, y: Int32, screenWidth: Int32, screenHeight: Int32) throws {
        try Self.throwIfLocked()
        let point = CGPoint(x: CGFloat(x) / 65535.0 * CGFloat(screenWidth),
                            y: CGFloat(y) / 65535.0 * CGFloat(screenHeight))
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
            throw InputInjectionError.eventCreationFailed
        }
        event.post(tap: .cgSessionEventTap)
    }

    public func injectMouseMoveRelative(dx: Int32, dy: Int32) throws {
        try Self.throwIfLocked()
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left) else {
            throw InputInjectionError.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        event.post(tap: .cgSessionEventTap)
    }

    public func injectMouseButton(button: UInt8, down: Bool, at point: CGPoint) throws {
        try Self.throwIfLocked()
        let (cgButton, downType, upType): (CGMouseButton, CGEventType, CGEventType) = switch button {
        case 1: (.right, .rightMouseDown, .rightMouseUp)
        case 2: (.center, .otherMouseDown, .otherMouseUp)
        default: (.left, .leftMouseDown, .leftMouseUp)
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: down ? downType : upType, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputInjectionError.eventCreationFailed
        }
        if button >= 3 {
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        }
        event.post(tap: .cgSessionEventTap)
    }

    public func injectScroll(dx: Int16, dy: Int16) throws {
        try Self.throwIfLocked()
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) else {
            throw InputInjectionError.eventCreationFailed
        }
        event.post(tap: .cgSessionEventTap)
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
