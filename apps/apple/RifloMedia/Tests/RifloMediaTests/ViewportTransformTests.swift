import CoreGraphics
import XCTest
@testable import RifloMedia

final class ViewportTransformTests: XCTestCase {
    private func viewport(video: CGSize = CGSize(width: 1920, height: 1080),
                          view: CGSize = CGSize(width: 1000, height: 1000)) -> ViewportTransform {
        ViewportTransform(videoSize: video, viewSize: view)
    }

    private func assertPoint(_ point: CGPoint, _ x: CGFloat, _ y: CGFloat, accuracy: CGFloat = 0.0001, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(point.x, x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(point.y, y, accuracy: accuracy, file: file, line: line)
    }

    func testFitIsAspectPreservingCenteredDefault() {
        let viewport = viewport()
        let rect = viewport.videoRect
        XCTAssertEqual(rect.width, 1000, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 562.5, accuracy: 0.0001)
        XCTAssertEqual(rect.minX, 0, accuracy: 0.0001)
        XCTAssertEqual(rect.minY, 218.75, accuracy: 0.0001)
        XCTAssertEqual(viewport.zoom, 1)
        XCTAssertEqual(viewport.pan, .zero)
        XCTAssertFalse(viewport.canPan)
    }

    func testFitRectMatchesLegacyMetalLetterbox() {
        let viewport = viewport()
        let legacy = MetalRenderer.fittedRect(video: viewport.videoSize, in: viewport.viewSize)
        XCTAssertEqual(viewport.videoRect, legacy)
    }

    func testActualSizeUsesOneLogicalPointPerVideoPixel() {
        var viewport = viewport()
        viewport.setMode(.actualSize)
        let rect = viewport.videoRect
        XCTAssertEqual(viewport.scale, 1)
        XCTAssertEqual(rect.width, 1920, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 1080, accuracy: 0.0001)
        XCTAssertEqual(rect.minX, -460, accuracy: 0.0001)
        XCTAssertEqual(rect.minY, -40, accuracy: 0.0001)
        XCTAssertTrue(viewport.canPan)
    }

    func testModeSelectionResetsZoomAndPan() {
        var viewport = viewport()
        viewport.zoomAt(2, focalPoint: CGPoint(x: 500, y: 500))
        viewport.panBy(CGPoint(x: 40, y: 20))
        XCTAssertNotEqual(viewport.zoom, 1)
        viewport.setMode(.fit)
        XCTAssertEqual(viewport.zoom, 1)
        XCTAssertEqual(viewport.pan, .zero)
        XCTAssertEqual(viewport.videoRect.minY, 218.75, accuracy: 0.0001)
    }

    func testFocalZoomKeepsVideoPointUnderFocalPoint() {
        var viewport = viewport()
        let focal = CGPoint(x: 550, y: 550)
        let before = viewport.unitPoint(forViewPoint: focal)
        viewport.zoomAt(2, focalPoint: focal)
        let after = viewport.unitPoint(forViewPoint: focal)
        XCTAssertEqual(viewport.zoom, 2, accuracy: 0.0001)
        XCTAssertNotNil(before)
        XCTAssertNotNil(after)
        if let before, let after {
            assertPoint(after, before.x, before.y, accuracy: 0.0001)
        }
    }

    func testZoomIsClampedAndInvalidFactorIgnored() {
        var viewport = viewport()
        viewport.zoomAt(1000, focalPoint: CGPoint(x: 500, y: 500))
        XCTAssertEqual(viewport.zoom, ViewportTransform.maximumZoom)
        viewport.zoomAt(0, focalPoint: CGPoint(x: 500, y: 500))
        XCTAssertEqual(viewport.zoom, ViewportTransform.maximumZoom)
        viewport.zoomAt(0.000001, focalPoint: CGPoint(x: 500, y: 500))
        XCTAssertEqual(viewport.zoom, ViewportTransform.minimumZoom)
    }

    func testPanClampNeverOpensEmptyAreaInsideView() {
        var viewport = ViewportTransform(
            videoSize: CGSize(width: 1920, height: 1080),
            viewSize: CGSize(width: 1000, height: 700),
            mode: .actualSize
        )
        viewport.panBy(CGPoint(x: 10_000, y: 10_000))
        XCTAssertEqual(viewport.videoRect.minX, 0, accuracy: 0.0001)
        XCTAssertEqual(viewport.videoRect.minY, 0, accuracy: 0.0001)
        viewport.panBy(CGPoint(x: -20_000, y: -20_000))
        XCTAssertEqual(viewport.videoRect.maxX, 1000, accuracy: 0.0001)
        XCTAssertEqual(viewport.videoRect.maxY, 700, accuracy: 0.0001)
    }

    func testUndersizedAxisCannotPanAndGeometryChangeReclamps() {
        var viewport = ViewportTransform(
            videoSize: CGSize(width: 1920, height: 1080),
            viewSize: CGSize(width: 3000, height: 700),
            mode: .actualSize
        )
        viewport.panBy(CGPoint(x: 500, y: 500))
        XCTAssertEqual(viewport.pan.x, 0, "video görünümü aşmayan eksende pan merkezde kilitli")
        XCTAssertGreaterThan(viewport.pan.y, 0)

        viewport.updateGeometry(video: CGSize(width: 1920, height: 1080), view: CGSize(width: 3000, height: 2000))
        XCTAssertEqual(viewport.pan, .zero)
        XCTAssertFalse(viewport.canPan)
        XCTAssertEqual(viewport.videoRect.minX, 540, accuracy: 0.0001)
        XCTAssertEqual(viewport.videoRect.minY, 460, accuracy: 0.0001)
    }

    func testInverseMappingCenterAndClampContract() {
        let viewport = viewport()
        let center = viewport.unitPoint(forViewPoint: CGPoint(x: 500, y: 500))
        XCTAssertNotNil(center)
        if let center { assertPoint(center, 0.5, 0.5) }

        // Üst letterbox: mevcut input davranışı kenara clamp'ler; strict mod nil döner.
        let clamped = viewport.unitPoint(forViewPoint: CGPoint(x: 500, y: 50))
        XCTAssertNotNil(clamped)
        if let clamped { assertPoint(clamped, 0.5, 0) }
        XCTAssertNil(viewport.unitPoint(forViewPoint: CGPoint(x: 500, y: 50), clampToEdges: false))
    }

    func testForwardInverseRoundtripWithZoomAndPan() {
        var viewport = viewport()
        viewport.zoomAt(2, focalPoint: CGPoint(x: 500, y: 500))
        viewport.panBy(CGPoint(x: 80, y: -30))
        let unit = CGPoint(x: 0.25, y: 0.75)
        let viewPoint = viewport.viewPoint(forUnitPoint: unit)
        let roundtrip = viewport.unitPoint(forViewPoint: viewPoint, clampToEdges: false)
        XCTAssertNotNil(roundtrip)
        if let roundtrip { assertPoint(roundtrip, unit.x, unit.y, accuracy: 0.0001) }
    }

    func testScrollZoomFactorDirection() {
        XCTAssertGreaterThan(ViewportTransform.zoomFactor(forScrollDelta: 100), 1)
        XCTAssertLessThan(ViewportTransform.zoomFactor(forScrollDelta: -100), 1)
        XCTAssertEqual(ViewportTransform.zoomFactor(forScrollDelta: 0), 1)
    }

    func testInvalidGeometryProducesNoMapping() {
        var viewport = ViewportTransform()
        XCTAssertEqual(viewport.videoRect, .zero)
        XCTAssertNil(viewport.unitPoint(forViewPoint: CGPoint(x: 10, y: 10)))
        viewport.zoomAt(2, focalPoint: CGPoint(x: 10, y: 10))
        viewport.panBy(CGPoint(x: 10, y: 10))
        XCTAssertEqual(viewport.pan, .zero)
    }
}
