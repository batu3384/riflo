import Foundation
import RifloCore

/// Metni HID tuş olaylarına çevirir (US düzeni konumları). Yazılım klavyesi ve
/// "Metin gönder" aynı tabloyu kullanır.
enum KeyText {
    static func hidUsage(for char: Character) -> (UInt32, Bool)? {
        switch char {
        case "a"..."z":
            return (0x04 + UInt32(char.asciiValue! - Character("a").asciiValue!), false)
        case "A"..."Z":
            return (0x04 + UInt32(char.asciiValue! - Character("A").asciiValue!), true)
        case "1"..."9":
            return (0x1E + UInt32(char.asciiValue! - Character("1").asciiValue!), false)
        case "0": return (0x27, false)
        case "\n": return (0x28, false)  // return
        case "\t": return (0x2B, false)  // tab
        case " ": return (0x2C, false)    // space
        case "-": return (0x2D, false)
        case "=": return (0x2E, false)
        case "[": return (0x2F, false)
        case "]": return (0x30, false)
        case "\\": return (0x31, false)
        case ";": return (0x33, false)
        case "'": return (0x34, false)
        case "`": return (0x35, false)
        case ",": return (0x36, false)
        case ".": return (0x37, false)
        case "/": return (0x38, false)
        // shift'li semboller — US layout
        case "!": return (0x1E, true)
        case "@": return (0x1F, true)
        case "#": return (0x20, true)
        case "$": return (0x21, true)
        case "%": return (0x22, true)
        case "^": return (0x23, true)
        case "&": return (0x24, true)
        case "*": return (0x25, true)
        case "(": return (0x26, true)
        case ")": return (0x27, true)
        case "_": return (0x2D, true)
        case "+": return (0x2E, true)
        case "{": return (0x2F, true)
        case "}": return (0x30, true)
        case "|": return (0x31, true)
        case ":": return (0x33, true)
        case "\"": return (0x34, true)
        case "~": return (0x35, true)
        case "<": return (0x36, true)
        case ">": return (0x37, true)
        case "?": return (0x38, true)
        default: return nil
        }
    }

    /// riflo_protocol::UNICODE_KEY_FLAG — karakterin kendisini taşıyan metin tuşu.
    static let unicodeFlag: UInt32 = 0x8000_0000

    /// Klavye düzeninden bağımsız gönderilmesi gereken yazdırılabilir karakter mi?
    /// Enter/Tab/Boşluk ve kontrol/özel tuş karakterleri hariç.
    static func unicodeUsage(for char: Character) -> UInt32? {
        guard char != " ", char != "\n", char != "\r", char != "\t",
              char.unicodeScalars.count == 1, let scalar = char.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar),
              !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        return unicodeFlag | scalar.value
    }

    /// Metni tuş olaylarına çevirir. Yazdırılabilir karakterler Unicode metin tuşu
    /// olarak gider: karşı tarafın klavye düzeni ne olursa olsun aynı karakter çıkar
    /// (eskiden US konumu gönderiliyordu; Türkçe düzenli Mac'te @ yerine ' çıkıyor,
    /// ı ş ğ ü ö ç hiç gönderilemiyordu).
    static func events(for text: String) -> [InputEvent] {
        var events: [InputEvent] = []
        for char in text {
            if let usage = unicodeUsage(for: char) {
                events.append(.key(usageId: usage, down: true))
                events.append(.key(usageId: usage, down: false))
                continue
            }
            guard let (usage, shift) = hidUsage(for: char == "\r" ? "\n" : char) else { continue }
            if shift { events.append(.key(usageId: 0xE1, down: true)) }
            events.append(.key(usageId: usage, down: true))
            events.append(.key(usageId: usage, down: false))
            if shift { events.append(.key(usageId: 0xE1, down: false)) }
        }
        return events
    }
}

/// Tek dokunuşla gönderilen sistem kısayolları.
public struct RemoteShortcut: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    let modifiers: [UInt32]
    let key: UInt32

    var events: [InputEvent] {
        modifiers.map { .key(usageId: $0, down: true) }
            + [.key(usageId: key, down: true), .key(usageId: key, down: false)]
            + modifiers.reversed().map { .key(usageId: $0, down: false) }
    }

    static let cmd: UInt32 = 0xE3, shift: UInt32 = 0xE1, ctrl: UInt32 = 0xE0, alt: UInt32 = 0xE2

    // computed: başlıklar her erişimde yeniden çözülür — stored static dizi
    // ilk dilde donuyordu, dil değişimi kısayol menüsüne yansımıyordu
    @MainActor public static var mac: [RemoteShortcut] {
        [
            .init(id: "mission", title: "Mission Control", symbol: "rectangle.3.group", modifiers: [ctrl], key: 0x52),
            .init(id: "spotlight", title: "Spotlight", symbol: "magnifyingglass", modifiers: [cmd], key: 0x2C),
            .init(id: "switcher", title: L10n.s("Uygulama değiştir (⌘⇥)"), symbol: "square.stack.3d.up", modifiers: [cmd], key: 0x2B),
            .init(id: "desktop", title: L10n.s("Masaüstünü göster"), symbol: "menubar.dock.rectangle", modifiers: [], key: 0x44),
            .init(id: "shot", title: L10n.s("Ekran görüntüsü (⌘⇧4)"), symbol: "camera.viewfinder", modifiers: [cmd, shift], key: 0x21),
            .init(id: "forcequit", title: L10n.s("Uygulamadan çıkmaya zorla"), symbol: "xmark.octagon", modifiers: [cmd, alt], key: 0x29),
            .init(id: "lock", title: L10n.s("Ekranı kilitle"), symbol: "lock", modifiers: [ctrl, cmd], key: 0x14)
        ]
    }

    @MainActor public static var windows: [RemoteShortcut] {
        [
            .init(id: "cad", title: "Ctrl + Alt + Del", symbol: "exclamationmark.shield", modifiers: [ctrl, alt], key: 0x4C),
            .init(id: "taskmgr", title: L10n.s("Görev Yöneticisi"), symbol: "list.bullet.rectangle", modifiers: [ctrl, shift], key: 0x29),
            .init(id: "alttab", title: L10n.s("Pencere değiştir (Alt+Tab)"), symbol: "square.stack.3d.up", modifiers: [alt], key: 0x2B),
            .init(id: "desktop", title: L10n.s("Masaüstünü göster"), symbol: "menubar.dock.rectangle", modifiers: [cmd], key: 0x07),
            .init(id: "start", title: L10n.s("Başlat menüsü"), symbol: "square.grid.2x2", modifiers: [ctrl], key: 0x29),
            .init(id: "lock", title: L10n.s("Ekranı kilitle"), symbol: "lock", modifiers: [cmd], key: 0x0F)
        ]
    }
}
