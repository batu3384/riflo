import XCTest
@testable import RifloTouch

final class GestureEngineTests: XCTestCase {

    private func sample(_ id: Int, _ phase: TouchSample.Phase, _ x: Double, _ y: Double, _ t: Double) -> TouchSample {
        TouchSample(id: id, phase: phase, x: x, y: y, time: t)
    }

    func testQuickTapProducesLeftClick() {
        var engine = GestureEngine()
        XCTAssertEqual(engine.handle(sample(1, .began, 100, 100, 0.0)), [])
        let out = engine.handle(sample(1, .ended, 100, 100, 0.15))
        XCTAssertEqual(out, [.click(button: 1)])
    }

    func testDoubleTapProducesDoubleClick() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(1, .ended, 100, 100, 0.15))
        _ = engine.handle(sample(1, .began, 100, 100, 0.25))
        let out = engine.handle(sample(1, .ended, 100, 100, 0.38))
        XCTAssertEqual(out, [.doubleClick(button: 1)])
    }

    func testSlowTapIsNotClick() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        let out = engine.handle(sample(1, .ended, 100, 100, 0.40))
        XCTAssertEqual(out, [])
    }

    func testDragBeyondThresholdProducesRelativeMoves() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        // 30pt/50ms = 600 pt/sn > eşik — hızlanma uygulanır: 30*2.2=66
        let first = engine.handle(sample(1, .moved, 130, 100, 0.05))
        XCTAssertEqual(first, [.cursorRelative(dx: 66, dy: 0)])
        // 22.4pt/30ms ≈ 745 pt/sn — hızlanma: 20*2.2=44, 10*2.2=22
        let second = engine.handle(sample(1, .moved, 150, 110, 0.08))
        XCTAssertEqual(second, [.cursorRelative(dx: 44, dy: 22)])
        XCTAssertEqual(engine.handle(sample(1, .ended, 150, 110, 0.09)), [])
    }

    func testSlowSmallMoveStaysOneToOne() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        // tap penceresi (250ms) sonrası küçük hareket: 5pt/50ms = 100 pt/sn < eşik — 1:1
        let first = engine.handle(sample(1, .moved, 105, 100, 0.3))
        XCTAssertEqual(first, [.cursorRelative(dx: 5, dy: 0)])
    }

    func testAccelerationCurveAppliesAboveThreshold() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(1, .moved, 101, 100, 0.01))
        // 16ms'de 20pt → 1250 pt/sn > 180 eşiği — 2.2x kazanç: 44
        let fast = engine.handle(sample(1, .moved, 121, 100, 0.026))
        XCTAssertEqual(fast, [.cursorRelative(dx: 44, dy: 0)])
    }

    func testTwoFingerTapProducesRightClick() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(2, .began, 140, 100, 0.03))
        let out = engine.handle(sample(1, .ended, 100, 100, 0.15))
        XCTAssertEqual(out, [.click(button: 2)])
    }

    func testTwoFingerDragProducesScroll() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(2, .began, 140, 100, 0.03))
        let out = engine.handle(sample(1, .moved, 100, 140, 0.10))
        // scroll yönü terslenir: parmak aşağı → içerik yukarı (doğal scroll)
        XCTAssertEqual(out, [.scroll(deltaX: 0, deltaY: -40)])
        let cont = engine.handle(sample(1, .moved, 100, 160, 0.14))
        XCTAssertEqual(cont, [.scroll(deltaX: 0, deltaY: -20)])
        XCTAssertEqual(engine.handle(sample(1, .ended, 100, 160, 0.2)), [])
    }

    func testLongPressThenMoveDragsWithButtonHeld() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        // UI zamanlayıcısı tetikler
        let fired = engine.longPressFired()
        XCTAssertEqual(fired, [.buttonDown(button: 1)])
        let drag = engine.handle(sample(1, .moved, 120, 100, 0.6))
        XCTAssertEqual(drag, [.cursorRelative(dx: 20, dy: 0)])
        let up = engine.handle(sample(1, .ended, 120, 100, 0.7))
        XCTAssertEqual(up, [.buttonUp(button: 1)])
    }

    func testLongPressTimeoutMoveStartsDragEvenWithoutExplicitFire() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        // UI fire etmeyi kaçırsa bile süre dolunca ilk hareket drag başlatır
        let out = engine.handle(sample(1, .moved, 115, 100, 0.6))
        XCTAssertEqual(out.first, .buttonDown(button: 1))
    }

    func testCancelledTouchEndsGestureCleanly() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(1, .moved, 130, 100, 0.05))
        _ = engine.handle(sample(1, .cancelled, 130, 100, 0.1))
        // yeni dokunma temiz durumda başlamalı
        _ = engine.handle(sample(2, .began, 200, 200, 0.5))
        let tap = engine.handle(sample(2, .ended, 200, 200, 0.6))
        XCTAssertEqual(tap, [.click(button: 1)])
    }

    func testSmallJitterDuringTapDoesNotCancelClick() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(1, .moved, 105, 103, 0.05)) // eşik altı jitter
        let out = engine.handle(sample(1, .ended, 105, 103, 0.15))
        XCTAssertEqual(out, [.click(button: 1)])
    }

    func testSubPixelDeltasAccumulateToZeroOutput() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        _ = engine.handle(sample(1, .moved, 112.4, 100, 0.05))
        // 0.3pt delta — yuvarlama sonrası sıfır, output üretilmemeli
        let tiny = engine.handle(sample(1, .moved, 112.6, 100, 0.06))
        XCTAssertEqual(tiny, [])
    }
}

extension GestureEngineTests {
    func testSlowConsistentMovementWithinTapWindowTriggersOnDisplacement() {
        var engine = GestureEngine()
        _ = engine.handle(sample(1, .began, 100, 100, 0.0))
        // tek yönlü tutarlı yavaş hareket: displacement 12pt'ye ulaşınca imleç hareketi başlar
        _ = engine.handle(sample(1, .moved, 104, 100, 0.05))
        _ = engine.handle(sample(1, .moved, 108, 100, 0.10))
        _ = engine.handle(sample(1, .moved, 112, 100, 0.15))
        let fourth = engine.handle(sample(1, .moved, 116, 100, 0.20))
        XCTAssertFalse(fourth.isEmpty, "tutarlı yavaş hareket ölü kalmamalı")
    }
}

// MARK: - directTouch mutlak eşleme

extension GestureEngineTests {
    /// directTouch: dokunma pozisyonu view boyutuna normalize edilerek mutlak imleç konumu üretir.
    func testDirectTouchBeganProducesAbsolutePosition() {
        var engine = GestureEngine(mode: .directTouch)
        engine.setViewSize(width: 400, height: 800)
        let out = engine.handle(sample(1, .began, 200, 400, 0.0))
        XCTAssertEqual(out, [.cursorAbsolute(xNorm: 0.5, yNorm: 0.5)])
    }

    func testDirectTouchMovedTracksAbsolutePosition() {
        var engine = GestureEngine(mode: .directTouch)
        engine.setViewSize(width: 400, height: 800)
        _ = engine.handle(sample(1, .began, 200, 400, 0.0))
        let out = engine.handle(sample(1, .moved, 100, 200, 0.05))
        XCTAssertEqual(out, [.cursorAbsolute(xNorm: 0.25, yNorm: 0.25)])
    }

    /// directTouch'ta tap hâlâ click üretir — imleç zaten dokunulan noktada.
    func testDirectTouchTapProducesClick() {
        var engine = GestureEngine(mode: .directTouch)
        engine.setViewSize(width: 400, height: 800)
        _ = engine.handle(sample(1, .began, 200, 400, 0.0))
        let out = engine.handle(sample(1, .ended, 200, 400, 0.15))
        XCTAssertEqual(out, [.click(button: 1)])
    }

    /// trackpad modu view size verilse bile göreli davranışını korur.
    func testTrackpadModeIgnoresViewSize() {
        var engine = GestureEngine(mode: .trackpad)
        engine.setViewSize(width: 400, height: 800)
        _ = engine.handle(sample(1, .began, 200, 400, 0.0))
        let out = engine.handle(sample(1, .moved, 230, 400, 0.05))
        // göreli + hızlanma — mutlak değil
        guard case .cursorRelative = out.first else {
            return XCTFail("trackpad modu göreli üretmeli, gelen: \(out)")
        }
    }

    /// view size bilinmiyorsa directTouch mutlak üretemez — güvenli boş çıkış.
    func testDirectTouchWithoutViewSizeProducesNothing() {
        var engine = GestureEngine(mode: .directTouch)
        let out = engine.handle(sample(1, .began, 200, 400, 0.0))
        XCTAssertEqual(out, [])
    }
}
