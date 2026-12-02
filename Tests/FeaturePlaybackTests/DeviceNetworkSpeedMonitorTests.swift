import CoreModels
import XCTest
@testable import FeaturePlayback

final class DeviceNetworkSpeedMonitorTests: XCTestCase {
    func testByteDeltaUsesTheSampleInterval() {
        XCTAssertEqual(
            NetworkSpeedMath.bytesPerSecond(previous: 1_000, current: 3_001_000, interval: 2),
            1_500_000
        )
        XCTAssertEqual(
            NetworkSpeedMath.bytesPerSecond(previous: 10, current: 1_010, interval: 1),
            1_000
        )
        XCTAssertEqual(
            NetworkSpeedMath.bytesPerSecond(previous: 10, current: 10, interval: 1),
            0
        )
        XCTAssertEqual(NetworkSpeedMath.bytesPerSecond(previous: 10, current: 0, interval: 1), 0,
                       "A counter reset must not produce a huge negative spike.")
        XCTAssertEqual(NetworkSpeedMath.bytesPerSecond(previous: 10, current: 100, interval: 0), 0)
    }

    func testSmoothingStaysNonNegativeAndConverges() {
        XCTAssertEqual(NetworkSpeedMath.smoothed(previous: 0, current: 100, factor: 0.35), 35, accuracy: 0.001)
        XCTAssertEqual(NetworkSpeedMath.smoothed(previous: 35, current: 100, factor: 0.35), 57.75, accuracy: 0.001)
        XCTAssertEqual(NetworkSpeedMath.smoothed(previous: 100, current: -50), 0)
        XCTAssertEqual(NetworkSpeedMath.smoothed(previous: .nan, current: 10), 0)
    }

    func testOnlyPhysicalInterfacesCount() {
        let interfaces = [
            NetworkSpeedInterface(name: "en0", receivedBytes: 1_000, isUp: true, isLoopback: false),
            NetworkSpeedInterface(name: "pdp_ip0", receivedBytes: 500, isUp: true, isLoopback: false),
            NetworkSpeedInterface(name: "lo0", receivedBytes: 9_000, isUp: true, isLoopback: true),
            NetworkSpeedInterface(name: "utun3", receivedBytes: 4_000, isUp: true, isLoopback: false),
            NetworkSpeedInterface(name: "awdl0", receivedBytes: 3_000, isUp: true, isLoopback: false),
            NetworkSpeedInterface(name: "en5", receivedBytes: 2_000, isUp: false, isLoopback: false),
            NetworkSpeedInterface(name: "neta", receivedBytes: 7_000, isUp: true, isLoopback: false)
        ]
        XCTAssertEqual(NetworkSpeedReader.downloadedBytes(from: interfaces), 1_500)
        XCTAssertTrue(NetworkSpeedReader.isPhysicalInterface("en0"))
        XCTAssertTrue(NetworkSpeedReader.isPhysicalInterface("pdp_ip1"))
        XCTAssertFalse(NetworkSpeedReader.isPhysicalInterface("lo0"))
        XCTAssertFalse(NetworkSpeedReader.isPhysicalInterface("awdl0"))
        XCTAssertFalse(NetworkSpeedReader.isPhysicalInterface("utun0"))
    }

    func testRateFormattingNeverShowsTheUnavailablePlaceholder() {
        XCTAssertEqual(PlayerStatusMetrics.networkRate(bytesPerSecond: nil), "0.0 MB/s")
        XCTAssertEqual(PlayerStatusMetrics.networkRate(bytesPerSecond: 0), "0.0 MB/s")
        XCTAssertEqual(PlayerStatusMetrics.networkRate(bytesPerSecond: 40_000), "0.04 MB/s")
        XCTAssertEqual(PlayerStatusMetrics.networkRate(bytesPerSecond: 1_500_000), "1.5 MB/s")
        XCTAssertEqual(PlayerStatusMetrics.networkRate(bytesPerSecond: 29_800_000), "29.8 MB/s")
    }

    func testReaderFindsPhysicalInterfacesOnThisHost() {
        let interfaces = NetworkSpeedReader.read()
        XCTAssertFalse(interfaces.isEmpty)
        XCTAssertTrue(
            interfaces.contains { NetworkSpeedReader.isPhysicalInterface($0.name) },
            "Expected a physical interface (en* or pdp_ip*): \(interfaces.map(\.name))"
        )
    }
}
