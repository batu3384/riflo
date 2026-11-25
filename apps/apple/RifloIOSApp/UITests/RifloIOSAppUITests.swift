import XCTest

/// İlk gerçek cross-device oturum doğrulaması:
/// macOS harness hostu (riflo-e2e-adv, pairing armed) advertise ederken
/// iOS client cihazı keşfedip PIN ile eşleşip QUIC oturumu açmalı.
/// PIN /tmp/riflo-test-pin dosyasından okunur — harness advertise modu yazar.
final class RifloIOSAppUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPairAndConnectToAdvertisedHost() throws {
        guard let pin = try? String(contentsOfFile: "/tmp/riflo-test-pin", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), pin.count == 6 else {
            throw XCTSkip("harness advertise modu çalışmıyor — /tmp/riflo-test-pin yok")
        }

        let app = XCUIApplication()
        app.launch()

        // 1) discovery — cihaz listesinde harness hostu görünmeli
        let deviceButton = app.buttons["riflo-e2e-adv"]
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 20), "harness hostu keşfedilemedi")
        deviceButton.tap()

        // 2) PIN alert — 6 haneli alan doldurulup Bağlan'a basılır
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "PIN alert açılmadı")
        let pinField = alert.textFields.firstMatch
        XCTAssertTrue(pinField.waitForExistence(timeout: 3), "PIN alanı bulunamadı")
        pinField.tap()
        pinField.typeText(pin)
        alert.buttons["Bağlan"].tap()

        // 3) oturum — connected state'te session ekranı açılmalı
        // pairing + QUIC connect ağ gecikmesiyle birkaç saniye sürebilir
        let sessionSurface = app.otherElements["riflo-session-surface"]
        XCTAssertTrue(sessionSurface.waitForExistence(timeout: 20), "oturum ekranı açılmadı — pairing/connect başarısız")

        // 4) cross-device video — harness sentetik akışı decode edilip render edilmeli
        let frameIndicator = app.staticTexts["riflo-video-frames"]
        XCTAssertTrue(frameIndicator.waitForExistence(timeout: 20), "video karesi decode edilmedi — cross-device video akışı çalışmıyor")
    }
}
