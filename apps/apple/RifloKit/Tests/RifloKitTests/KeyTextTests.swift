import Testing
@testable import RifloKit
import RifloCore

@MainActor @Suite struct KeyTextTests {
    private func keys(_ events: [InputEvent]) -> [String] {
        events.compactMap { if case .key(let usage, let down) = $0 { return "\(usage)\(down ? "+" : "-")" } else { return nil } }
    }

    private func u(_ c: Character) -> String { "\(0x8000_0000 | c.unicodeScalars.first!.value)" }

    @Test func printableCharactersTravelAsUnicode() {
        #expect(keys(KeyText.events(for: "A")) == [u("A") + "+", u("A") + "-"])
        #expect(keys(KeyText.events(for: "şğ")) == [u("ş") + "+", u("ş") + "-", u("ğ") + "+", u("ğ") + "-"])
        #expect(keys(KeyText.events(for: "@")) == [u("@") + "+", u("@") + "-"])
    }

    @Test func controlKeysStayPositional() {
        #expect(keys(KeyText.events(for: " \n\t")) == ["44+", "44-", "40+", "40-", "43+", "43-"])
        #expect(KeyText.unicodeUsage(for: Character(Unicode.Scalar(0xF700)!)) == nil, "ok tuşu karakteri Unicode gitmemeli")
    }

    @Test func shortcutReleasesModifiersInReverse() {
        let shot = RemoteShortcut.mac.first { $0.id == "shot" }!
        #expect(keys(shot.events) == ["227+", "225+", "33+", "33-", "225-", "227-"])
    }

    @Test func everyShortcutBalanced() {
        for shortcut in RemoteShortcut.mac + RemoteShortcut.windows {
            let list = keys(shortcut.events)
            #expect(list.filter { $0.hasSuffix("+") }.count == list.filter { $0.hasSuffix("-") }.count)
        }
    }
}
