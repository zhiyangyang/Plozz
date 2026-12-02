import XCTest
@testable import FeaturePlayback

final class PlaybackStartGateTests: XCTestCase {
    func testFrozenClockDoesNotRevealEvenWhenPlaying() {
        var gate = PlaybackStartGate()
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.2, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.2, isPlaying: true, hasStarted: false))
    }

    func testRealClockAdvanceRevealsAfterRequiredProgress() {
        var gate = PlaybackStartGate()
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.25, isPlaying: true, hasStarted: false))
        XCTAssertTrue(gate.update(currentTime: 220.5, isPlaying: true, hasStarted: false))
    }

    func testClockProgressWithoutAdvancingVideoFramesDoesNotReveal() {
        var gate = PlaybackStartGate()
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.5, isPlaying: false, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 221.5, isPlaying: true, hasStarted: false),
                       "Progress accumulated before frames arrived must be discarded")
        XCTAssertTrue(gate.update(currentTime: 222, isPlaying: true, hasStarted: false))
    }

    func testPauseDuringStartupResetsProgress() {
        var gate = PlaybackStartGate()
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.3, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.3, isPlaying: false, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.3, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.5, isPlaying: true, hasStarted: false))
        XCTAssertTrue(gate.update(currentTime: 220.9, isPlaying: true, hasStarted: false))
    }

    func testBackwardClockJumpResetsProgress() {
        var gate = PlaybackStartGate()
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 220.4, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 100, isPlaying: true, hasStarted: false))
        XCTAssertFalse(gate.update(currentTime: 100.3, isPlaying: true, hasStarted: false))
        XCTAssertTrue(gate.update(currentTime: 100.7, isPlaying: true, hasStarted: false))
    }

    func testAlreadyStartedPlayerClearsBookkeeping() {
        var gate = PlaybackStartGate()
        XCTAssertFalse(gate.update(currentTime: 220, isPlaying: true, hasStarted: false))
        XCTAssertTrue(gate.update(currentTime: 220.5, isPlaying: true, hasStarted: false))
        XCTAssertTrue(gate.update(currentTime: 221, isPlaying: true, hasStarted: true))
        XCTAssertFalse(gate.update(currentTime: 221, isPlaying: true, hasStarted: false),
                       "A fresh playback starts with no carried-over progress")
    }
}
