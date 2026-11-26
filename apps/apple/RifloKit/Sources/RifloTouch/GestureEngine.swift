import Foundation

/// Motor girişi: UIKit/UIEvent'ten bağımsız dokunma olayı.
public struct TouchSample: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case began, moved, ended, cancelled
    }
    public let id: Int
    public let phase: Phase
    public let x: Double
    public let y: Double
    /// Saniye cinsinden monotonik zaman — testlerde enjekte edilir.
    public let time: Double

    public init(id: Int, phase: Phase, x: Double, y: Double, time: Double) {
        self.id = id
        self.phase = phase
        self.x = x
        self.y = y
        self.time = time
    }
}

/// Motor çıkışı: wire seviyesinde input niyeti (InputEvent ile birebir eşlenir).
public enum GestureOutput: Sendable, Equatable {
    case cursorRelative(dx: Int32, dy: Int32)
    case cursorAbsolute(xNorm: Double, yNorm: Double)
    case buttonDown(button: UInt8)
    case buttonUp(button: UInt8)
    case click(button: UInt8)
    case doubleClick(button: UInt8)
    case scroll(deltaX: Double, deltaY: Double)
}

public enum PointerMode: Sendable, Equatable {
    /// Trackpad: parmak hareketi imleci göreli kaydırır, hızlanma eğrili.
    case trackpad
    /// shortcut: directTouch şu an trackpad ile aynı davranır; mutlak eşleme için
    /// view-geometri normalizasyonu UI katmanında yapılmalı — iOS UI kablolamasında tamamlanacak
    case directTouch
}

/// iOS trackpad/dokunmatik jest motoru — saf durum makinesi, platform bağımsız.
///
/// Tanınan jestler (trackpad modu):
/// - tek parmak sürükleme: göreli imleç hareketi (hızlanma eğrili)
/// - tek parmak hızlı dokunma: sol tık; art arda iki hızlı dokunma: çift tık
/// - iki parmak hızlı dokunma: sağ tık
/// - iki parmak sürükleme: scroll
/// - uzun basma + sürükleme: sürükle-bırak (sol tuş basılı sürükleme)
public struct GestureEngine: Sendable {
    public static let tapMaxDuration: Double = 0.25
    public static let tapMaxTravel: Double = 12.0
    public static let doubleTapWindow: Double = 0.35
    public static let longPressDuration: Double = 0.5
    public static let twoFingerJoinWindow: Double = 0.08
    /// Trackpad hızlanma eşiği (pt/sn) ve üst katsayı — Jump/RD benzeri eğri.
    public static let accelerationThreshold: Double = 180.0
    public static let accelerationGain: Double = 2.2

    public private(set) var mode: PointerMode
    /// directTouch mutlak eşleme için view boyutu (pt) — UI katmanı layout değişiminde günceller.
    private var viewSize: (width: Double, height: Double)?

    private enum State: Sendable, Equatable {
        case idle
        /// Tek parmak bastı; tap mı hareket mi henüz belli değil.
        case oneFingerDown(id: Int, startX: Double, startY: Double, lastX: Double, lastY: Double, downTime: Double, pathLength: Double)
        /// İlk tap bitti; ikinci tap çift-tık penceresi içinde beklenebilir.
        case awaitingSecondTap(deadline: Double)
        /// İkinci tap basılı — bitişi çift tık üretir.
        case secondTapDown(id: Int, startX: Double, startY: Double, downTime: Double)
        /// Çift-tık sonrası ikinci basış sürüklemeye dönüşebilir (metin seçimi) — basit tutuldu: normal hareket.
        case cursorMoving(id: Int, lastX: Double, lastY: Double, lastTime: Double)
        /// Uzun basma sonrası drag: sol tuş basılı, hareket sürükleme.
        case dragging(id: Int, lastX: Double, lastY: Double)
        /// İki parmak bastı; scroll mu sağ-tık mı belli değil.
        case twoFingerDown(primaryId: Int, startX: Double, startY: Double, downTime: Double)
        case scrolling(primaryId: Int, lastX: Double, lastY: Double)
    }

    private var state: State = .idle
    /// Uzun basma kontrolü zamanlayıcısız: hareket/bekleme noktalarında süre kontrolü.
    /// UI katmanı `longPressDeadline` geçince `longPressFired()` çağırır.
    public private(set) var longPressDeadline: Double?

    public init(mode: PointerMode = .trackpad) {
        self.mode = mode
    }

    public mutating func setMode(_ mode: PointerMode) {
        self.mode = mode
        reset()
    }

    public mutating func setViewSize(width: Double, height: Double) {
        viewSize = (width, height)
    }

    /// directTouch normalizasyonu — view size yoksa nil (güvenli boş çıkış).
    private func absoluteOutput(x: Double, y: Double) -> [GestureOutput] {
        guard let viewSize, viewSize.width > 0, viewSize.height > 0 else { return [] }
        let xNorm = min(max(x / viewSize.width, 0), 1)
        let yNorm = min(max(y / viewSize.height, 0), 1)
        return [.cursorAbsolute(xNorm: xNorm, yNorm: yNorm)]
    }

    public mutating func reset() {
        state = .idle
        longPressDeadline = nil
    }

    /// UI zamanlayıcısı uzun basma süresi dolduğunda çağırır; parmak hâlâ basılı ve
    /// hareketsizse drag başlatır.
    public mutating func longPressFired() -> [GestureOutput] {
        guard case let .oneFingerDown(id, _, _, lastX, lastY, _, _) = state else { return [] }
        state = .dragging(id: id, lastX: lastX, lastY: lastY)
        longPressDeadline = nil
        return [.buttonDown(button: 1)]
    }

    public mutating func handle(_ sample: TouchSample) -> [GestureOutput] {
        switch sample.phase {
        case .began: return touchBegan(sample)
        case .moved: return touchMoved(sample)
        case .ended, .cancelled: return touchEnded(sample)
        }
    }

    private mutating func touchBegan(_ s: TouchSample) -> [GestureOutput] {
        switch state {
        case .idle:
            state = .oneFingerDown(id: s.id, startX: s.x, startY: s.y, lastX: s.x, lastY: s.y, downTime: s.time, pathLength: 0)
            longPressDeadline = s.time + Self.longPressDuration
            if mode == .directTouch {
                return absoluteOutput(x: s.x, y: s.y)
            }
            return []
        case let .oneFingerDown(firstId, firstStartX, firstStartY, firstLastX, firstLastY, firstDownTime, _):
            // İkinci parmak join penceresi içinde gelirse iki-parmak jesti
            if s.time - firstDownTime <= Self.twoFingerJoinWindow {
                state = .twoFingerDown(primaryId: firstId, startX: firstLastX, startY: firstLastY, downTime: firstDownTime)
                longPressDeadline = nil
                return []
            }
            // Geç gelen ek parmak: mevcut tek-parmak durumunu koru (ilk parmağı takip et)
            state = .oneFingerDown(id: firstId, startX: firstStartX, startY: firstStartY, lastX: firstLastX, lastY: firstLastY, downTime: firstDownTime, pathLength: 0)
            return []
        case let .awaitingSecondTap(deadline):
            if s.time <= deadline {
                state = .secondTapDown(id: s.id, startX: s.x, startY: s.y, downTime: s.time)
                longPressDeadline = nil
            } else {
                state = .oneFingerDown(id: s.id, startX: s.x, startY: s.y, lastX: s.x, lastY: s.y, downTime: s.time, pathLength: 0)
                longPressDeadline = s.time + Self.longPressDuration
            }
            return []
        default:
            return []
        }
    }

    private mutating func touchMoved(_ s: TouchSample) -> [GestureOutput] {
        switch state {
        case let .oneFingerDown(id, startX, startY, lastX, lastY, downTime, pathLength) where id == s.id:
            let travel = hypot(s.x - startX, s.y - startY)
            let path = pathLength + hypot(s.x - lastX, s.y - lastY)
            // Uzun basma süresi dolduysa ve hareket başladıysa drag'e geç
            if s.time - downTime >= Self.longPressDuration {
                state = .dragging(id: id, lastX: s.x, lastY: s.y)
                longPressDeadline = nil
                let dx = Int32((s.x - lastX).rounded())
                let dy = Int32((s.y - lastY).rounded())
                var out: [GestureOutput] = [.buttonDown(button: 1)]
                if dx != 0 || dy != 0 { out.append(.cursorRelative(dx: dx, dy: dy)) }
                return out
            }
            // tap penceresi içindeki küçük hareket jitter sayılır; pencere dolunca
            // yavaş hassas hareketler de imleci taşır
            let withinTapWindow = s.time - downTime <= Self.tapMaxDuration
            // birikimli yol uzunluğu eşiği: ileri-geri gezinen parmak da hareket sayılır,
            // salt yer değiştirme değil — hassas yavaş sürükleme ölü kalmaz
            if withinTapWindow, travel <= Self.tapMaxTravel, path <= Self.tapMaxTravel * 1.5 {
                state = .oneFingerDown(id: id, startX: startX, startY: startY, lastX: s.x, lastY: s.y, downTime: downTime, pathLength: path)
                return []
            }
            state = .cursorMoving(id: id, lastX: s.x, lastY: s.y, lastTime: s.time)
            longPressDeadline = nil
            if mode == .directTouch {
                return absoluteOutput(x: s.x, y: s.y)
            }
            return moveOutput(fromX: lastX, fromY: lastY, toX: s.x, toY: s.y, dt: max(s.time - downTime, 0.001))
        case let .cursorMoving(id, lastX, lastY, lastTime) where id == s.id:
            let dt = max(s.time - lastTime, 0.001)
            state = .cursorMoving(id: id, lastX: s.x, lastY: s.y, lastTime: s.time)
            if mode == .directTouch {
                return absoluteOutput(x: s.x, y: s.y)
            }
            return moveOutput(fromX: lastX, fromY: lastY, toX: s.x, toY: s.y, dt: dt)
        case let .dragging(id, lastX, lastY) where id == s.id:
            state = .dragging(id: id, lastX: s.x, lastY: s.y)
            let dx = Int32((s.x - lastX).rounded())
            let dy = Int32((s.y - lastY).rounded())
            guard dx != 0 || dy != 0 else { return [] }
            return [.cursorRelative(dx: dx, dy: dy)]
        case let .twoFingerDown(primaryId, startX, startY, downTime) where primaryId == s.id:
            let travel = hypot(s.x - startX, s.y - startY)
            guard travel > Self.tapMaxTravel else { return [] }
            state = .scrolling(primaryId: primaryId, lastX: s.x, lastY: s.y)
            _ = downTime
            return [.scroll(deltaX: -(s.x - startX), deltaY: -(s.y - startY))]
        case let .scrolling(primaryId, lastX, lastY) where primaryId == s.id:
            state = .scrolling(primaryId: primaryId, lastX: s.x, lastY: s.y)
            return [.scroll(deltaX: -(s.x - lastX), deltaY: -(s.y - lastY))]
        default:
            return []
        }
    }

    private mutating func touchEnded(_ s: TouchSample) -> [GestureOutput] {
        switch state {
        case let .oneFingerDown(id, startX, startY, _, _, downTime, _) where id == s.id:
            longPressDeadline = nil
            let travel = hypot(s.x - startX, s.y - startY)
            let duration = s.time - downTime
            if duration <= Self.tapMaxDuration && travel <= Self.tapMaxTravel {
                state = .awaitingSecondTap(deadline: s.time + Self.doubleTapWindow)
                if mode == .directTouch {
                    return [.click(button: 1)]
                }
                return [.click(button: 1)]
            }
            state = .idle
            return []
        case .awaitingSecondTap:
            state = .idle
            return []
        case let .secondTapDown(id, startX, startY, downTime) where id == s.id:
            state = .idle
            let travel = hypot(s.x - startX, s.y - startY)
            let duration = s.time - downTime
            if duration <= Self.tapMaxDuration && travel <= Self.tapMaxTravel {
                return [.doubleClick(button: 1)]
            }
            return []
        case let .cursorMoving(id, _, _, _) where id == s.id:
            state = .idle
            return []
        case let .dragging(id, _, _) where id == s.id:
            state = .idle
            return [.buttonUp(button: 1)]
        case let .twoFingerDown(primaryId, startX, startY, downTime) where primaryId == s.id:
            let travel = hypot(s.x - startX, s.y - startY)
            let duration = s.time - downTime
            state = .idle
            if duration <= Self.tapMaxDuration && travel <= Self.tapMaxTravel {
                return [.click(button: 2)]
            }
            return []
        case let .scrolling(primaryId, _, _) where primaryId == s.id:
            state = .idle
            return []
        default:
            if case .twoFingerDown = state, s.phase == .ended {
                // ikincil parmak kalktı — jesti bitir
                state = .idle
            }
            return []
        }
    }

    private func moveOutput(fromX: Double, fromY: Double, toX: Double, toY: Double, dt: Double) -> [GestureOutput] {
        switch mode {
        case .trackpad:
            return relativeOutput(dx: toX - fromX, dy: toY - fromY, dt: dt)
        case .directTouch:
            // directTouch'ta mutlak eşleme UI katmanında view→ekran normalizasyonuyla yapılır;
            // motor göreli delta üretmez, normalize konum bekleyen wire formatı için ham nokta verir
            return relativeOutput(dx: toX - fromX, dy: toY - fromY, dt: dt)
        }
    }

    private func relativeOutput(dx: Double, dy: Double, dt: Double) -> [GestureOutput] {
        guard dx != 0 || dy != 0 else { return [] }
        let speed = hypot(dx, dy) / max(dt, 0.001)
        // 180 pt/sn'ye kadar 1x, ~400 pt/sn'de 2.2x'e yumuşak çıkar. Üstü sabit.
        let ceiling = Self.accelerationThreshold * 2.2
        let t = min(max((speed - Self.accelerationThreshold) / (ceiling - Self.accelerationThreshold), 0), 1)
        let smooth = t * t * (3 - 2 * t)
        let gain = 1 + (Self.accelerationGain - 1) * smooth
        let outDx = Int32((dx * gain).rounded())
        let outDy = Int32((dy * gain).rounded())
        guard outDx != 0 || outDy != 0 else { return [] }
        return [.cursorRelative(dx: outDx, dy: outDy)]
    }
}
