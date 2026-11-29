import Testing
@testable import RifloKit
import RifloMedia
import CoreGraphics

@Suite struct DeviceTests {
    @Test func platformFromTxt() {
        #expect(DevicePlatform(txt: "macos", name: "x") == .mac)
        #expect(DevicePlatform(txt: "windows", name: "x") == .windows)
        #expect(DevicePlatform(txt: "ios", name: "Batuhan iPad") == .ipad)
        #expect(DevicePlatform(txt: nil, name: "Batuhan Mac mini") == .mac)
        #expect(DevicePlatform(txt: nil, name: "DESKTOP-7Q2") == .windows)
    }

    @Test func macModelSymbol() {
        let mini = Device(id: "a", name: "Mac mini", platform: .mac, lanAddress: nil, isPaired: true, pairedAt: nil, lastUsed: nil, canWake: false)
        #expect(mini.symbol == "macmini")
        let book = Device(id: "a", name: "MacBook Air", platform: .mac, lanAddress: nil, isPaired: true, pairedAt: nil, lastUsed: nil, canWake: false)
        #expect(book.symbol == "laptopcomputer")
    }

    @Test func offlineDeviceUsesInternetPath() {
        let device = Device(id: "ab", name: "", platform: .windows, lanAddress: nil, isPaired: true, pairedAt: nil, lastUsed: nil, canWake: false)
        #expect(device.connectTarget.ip == "0.0.0.0")
        #expect(device.displayName == "Windows")
        var online = device
        online.lanAddress = .init(ip: "192.168.1.5", port: 4000)
        #expect(online.connectTarget.ip == "192.168.1.5")
        #expect(online.connectTarget.port == 4000)
    }

    @Test func letterboxKeepsAspect() {
        let fit = MetalRenderer.fittedRect(video: CGSize(width: 1920, height: 1080), in: CGSize(width: 1000, height: 1000))
        #expect(abs(fit.width - 1000) < 0.01)
        #expect(abs(fit.height - 562.5) < 0.01)
        #expect(abs(fit.minY - 218.75) < 0.01)
    }
}

@Suite struct LibraryInteractionTests {
    @Test func emptyGateHoldsRadarUntilMinimumElapses() {
        var gate = EmptyStateGateModel(empty: true)
        #expect(gate.showsEmpty)

        // İçerik erken gelir — radar flash'lanmaz, minimum süre çıkışı tamamlar.
        let restart = gate.update(empty: false)
        #expect(!restart)
        #expect(gate.showsEmpty)
        gate.minimumReached()
        #expect(!gate.showsEmpty)
    }

    @Test func emptyGateExitsImmediatelyAfterMinimumElapsed() {
        var gate = EmptyStateGateModel(empty: true)
        gate.minimumReached()
        #expect(gate.showsEmpty)

        let restart = gate.update(empty: false)
        #expect(!restart)
        #expect(!gate.showsEmpty)
    }

    @Test func emptyGateNeverDelaysInitiallyPopulatedLibrary() {
        var gate = EmptyStateGateModel(empty: false)
        #expect(!gate.showsEmpty)
        let restart = gate.update(empty: false)
        #expect(!restart)
        #expect(!gate.showsEmpty)
    }

    @Test func emptyGateReentersEmptyWithoutDelayAndStartsNewEpisode() {
        var gate = EmptyStateGateModel(empty: false)
        let firstEpisode = gate.update(empty: true)
        #expect(firstEpisode)
        #expect(gate.showsEmpty)
        gate.minimumReached()
        let exitRestart = gate.update(empty: false)
        #expect(!exitRestart)
        #expect(!gate.showsEmpty)

        // İkinci boş episode kendi minimumunu başlatır — önceki episode'dan
        // kalan "süre doldu" bayrağı erken çıkış üretmez.
        let secondEpisode = gate.update(empty: true)
        #expect(secondEpisode)
        #expect(gate.showsEmpty)
        let earlyExit = gate.update(empty: false)
        #expect(!earlyExit)
        #expect(gate.showsEmpty)
    }

    @Test func emptyGateReemptyingCancelsPendingExit() {
        var gate = EmptyStateGateModel(empty: true)
        let exitRestart = gate.update(empty: false)
        #expect(!exitRestart)
        let reenterRestart = gate.update(empty: true)
        #expect(!reenterRestart)

        // Aynı boş episode sürdüğü için sayaç çıkış yapmaz; sonra içerik gelirse
        // minimum çoktan dolduğu için beklemeden geçilir.
        gate.minimumReached()
        #expect(gate.showsEmpty)
        let finalExit = gate.update(empty: false)
        #expect(!finalExit)
        #expect(!gate.showsEmpty)
    }
}
