import AppKit
import Foundation
import RifloCore

final class ClipboardSync: @unchecked Sendable {
    private let pasteboard = NSPasteboard.general
    private var timer: Timer?
    private var lastChangeCount: Int = 0
    private var lastAppliedRemoteText: String?
    private let lock = NSLock()
    private let send: @Sendable (String) -> Void

    init(send: @escaping @Sendable (String) -> Void) {
        self.send = send
    }

    func start() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastChangeCount = self.pasteboard.changeCount
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.poll()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func poll() {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        lock.lock()
        let lastRemote = lastAppliedRemoteText
        lock.unlock()
        if text == lastRemote {
            return
        }
        send(text)
    }

    func applyRemote(_ text: String) {
        lock.lock()
        lastAppliedRemoteText = text
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.pasteboard.string(forType: .string) != text {
                self.pasteboard.clearContents()
                self.pasteboard.setString(text, forType: .string)
            }
            self.lastChangeCount = self.pasteboard.changeCount
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.timer?.invalidate()
            self?.timer = nil
        }
    }
}
