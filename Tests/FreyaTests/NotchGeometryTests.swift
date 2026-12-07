import XCTest

final class NotchGeometryTests: XCTestCase {
    /// 14" MacBook Pro-like screen: 32 pt notch, 200 pt wide, centered.
    private let notched = ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeAreaTop: 32,
        auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 656, height: 32),
        auxiliaryTopRightArea: CGRect(x: 856, y: 950, width: 656, height: 32)
    )

    func testMeasuresNotchFromAuxiliaryAreas() {
        let geometry = NotchGeometry(metrics: notched)
        XCTAssertTrue(geometry.hasNotch)
        XCTAssertEqual(geometry.notchSize, CGSize(width: 200, height: 32))
        XCTAssertEqual(geometry.notchMidX, 756)
    }

    func testCollapsedFrameIsCenteredAndFlushWithTop() {
        let geometry = NotchGeometry(metrics: notched)
        let frame = geometry.frame(for: geometry.collapsedSize)
        XCTAssertEqual(frame, CGRect(x: 632, y: 950, width: 248, height: 32))
        XCTAssertEqual(frame.maxY, 982)
    }

    func testFallsBackToCenteredPillWithoutNotch() {
        let plain = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                  safeAreaTop: 0,
                                  auxiliaryTopLeftArea: nil,
                                  auxiliaryTopRightArea: nil)
        let geometry = NotchGeometry(metrics: plain)
        XCTAssertFalse(geometry.hasNotch)
        XCTAssertEqual(geometry.notchSize, NotchGeometry.fallbackSize)
        XCTAssertEqual(geometry.notchMidX, 960)
    }

    func testContentClearsTheCameraCutout() {
        XCTAssertEqual(NotchGeometry(metrics: notched).safeAreaTop, 32)
    }
}
