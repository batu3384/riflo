import Testing
@testable import RifloKit
import RifloCore

@Suite struct KeyTextTests {
    private func keys(_ events: [InputEvent]) -> [String] {
        events.compactMap { if case .key(let usage, let down) = $0 { return "\(usage)\(down ? "+" : "-")" } else { return nil } }
    }

    @Test func uppercaseWrapsShift() {
        #expect(keys(KeyText.events(for: "A")) == ["225+", "4+", "4-", "225-"])
    }

    @Test func textAndEnter() {
        #expect(keys(KeyText.events(for: "a1\n")) == ["4+", "4-", "30+", "30-", "40+", "40-"])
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
