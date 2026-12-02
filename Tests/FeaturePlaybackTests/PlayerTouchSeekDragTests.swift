import CoreGraphics
import XCTest
@testable import FeaturePlayback

final class PlayerTouchSeekDragTests: XCTestCase {
    func testSpanAdaptsToDurationWithFloorsAndCeilings() {
        XCTAssertEqual(PlayerTouchSeekDrag.span(duration: 300), 60, accuracy: 0.001)
        XCTAssertEqual(PlayerTouchSeekDrag.span(duration: 2_700), 108, accuracy: 0.001)
        XCTAssertEqual(PlayerTouchSeekDrag.span(duration: 9_000), 180, accuracy: 0.001)
        XCTAssertEqual(PlayerTouchSeekDrag.span(duration: 0), 60)
        XCTAssertEqual(PlayerTouchSeekDrag.span(duration: .infinity), 60)
        XCTAssertEqual(PlayerTouchSeekDrag.span(duration: .nan), 60)
    }

    func testTargetClampsToThePlayableRange() {
        XCTAssertEqual(PlayerTouchSeekDrag.target(base: 100, fraction: 0, duration: 3_600), 100)
        XCTAssertEqual(PlayerTouchSeekDrag.target(base: 100, fraction: 0.5, duration: 3_600), 172, accuracy: 0.001)
        XCTAssertEqual(PlayerTouchSeekDrag.target(base: 3_500, fraction: 1, duration: 3_600), 3_600)
        XCTAssertEqual(PlayerTouchSeekDrag.target(base: 10, fraction: -1, duration: 3_600), 0)
        XCTAssertEqual(PlayerTouchSeekDrag.target(base: 10, fraction: 1, duration: 0), 0)
    }

    func testFractionIsClampedToOneScreen() {
        XCTAssertEqual(PlayerTouchSeekDrag.fraction(translationX: 50, width: 500), 0.1, accuracy: 0.001)
        XCTAssertEqual(PlayerTouchSeekDrag.fraction(translationX: 600, width: 500), 1)
        XCTAssertEqual(PlayerTouchSeekDrag.fraction(translationX: -600, width: 500), -1)
        XCTAssertEqual(PlayerTouchSeekDrag.fraction(translationX: 10, width: 0), 0)
    }

    func testAxisLock() {
        func axis(_ dx: CGFloat, _ dy: CGFloat, seek: Bool = true, levels: Bool = true) -> PlayerTouchSeekDrag.Axis? {
            PlayerTouchSeekDrag.axis(
                translation: CGSize(width: dx, height: dy), canSeek: seek, levelsEnabled: levels
            )
        }
        XCTAssertEqual(axis(100, 10), .horizontal)
        XCTAssertEqual(axis(10, 100), .vertical)
        XCTAssertNil(axis(100, 90), "A diagonal gesture belongs to neither mode")
        XCTAssertNil(axis(6, 6), "Below the dead zone nothing is claimed")
        XCTAssertEqual(axis(100, 200, levels: false), nil, "A vertical drag must not seek")
        XCTAssertEqual(axis(100, 10, levels: false), .horizontal)
        XCTAssertEqual(axis(10, 100, seek: false), .vertical)
        XCTAssertEqual(axis(100, 10, seek: false), nil, "A horizontal drag must not adjust levels")
        XCTAssertNil(axis(100, 10, seek: false, levels: false))
    }
}
