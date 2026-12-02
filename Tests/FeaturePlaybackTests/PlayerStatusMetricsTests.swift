import CoreModels
import XCTest
@testable import FeaturePlayback

final class PlayerStatusMetricsTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(hour: Int, minute: Int) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: hour, minute: minute))!
    }

    func testStreamRateUsesDecimalMegabytesPerSecond() {
        XCTAssertEqual(PlayerStatusMetrics.streamRate(bitsPerSecond: nil), "—")
        XCTAssertEqual(PlayerStatusMetrics.streamRate(bitsPerSecond: 0), "—")
        XCTAssertEqual(PlayerStatusMetrics.streamRate(bitsPerSecond: -1), "—")
        // 9.8 Mbps is 1.225 MB/s.
        XCTAssertEqual(PlayerStatusMetrics.streamRate(bitsPerSecond: 9_800_000), "1.2 MB/s")
        // 238.4 Mbps is the reference image's 29.8 MB/s.
        XCTAssertEqual(PlayerStatusMetrics.streamRate(bitsPerSecond: 238_400_000), "29.8 MB/s")
        // Low-rate audio stays readable instead of rounding to 0.0.
        XCTAssertEqual(PlayerStatusMetrics.streamRate(bitsPerSecond: 320_000), "0.04 MB/s")
    }

    func testClockFollowsTheLocaleClockSetting() {
        let noon = date(hour: 17, minute: 26)
        XCTAssertEqual(
            PlayerStatusMetrics.clock(date: noon, locale: Locale(identifier: "de_DE"), calendar: utc, timeZone: utc.timeZone),
            "17:26"
        )
        XCTAssertEqual(
            PlayerStatusMetrics.clock(date: noon, locale: Locale(identifier: "en_US"), calendar: utc, timeZone: utc.timeZone)
                .replacingOccurrences(of: "\u{202F}", with: " "),
            "5:26 PM"
        )
    }

    func testBatteryPercentAndBuckets() {
        XCTAssertEqual(PlayerStatusMetrics.batteryPercent(level: 0.75), "75%")
        XCTAssertEqual(PlayerStatusMetrics.batteryPercent(level: 1), "100%")
        XCTAssertEqual(PlayerStatusMetrics.batteryPercent(level: 0), "0%")
        XCTAssertEqual(PlayerStatusMetrics.batteryPercent(level: nil), "—")
        XCTAssertEqual(PlayerStatusMetrics.batteryPercent(level: -1), "—")

        XCTAssertEqual(PlayerStatusMetrics.batterySymbol(level: 0.10), "battery.0percent")
        XCTAssertEqual(PlayerStatusMetrics.batterySymbol(level: 0.20), "battery.25percent")
        XCTAssertEqual(PlayerStatusMetrics.batterySymbol(level: 0.50), "battery.50percent")
        XCTAssertEqual(PlayerStatusMetrics.batterySymbol(level: 0.80), "battery.75percent")
        XCTAssertEqual(PlayerStatusMetrics.batterySymbol(level: 0.95), "battery.100percent")
        XCTAssertEqual(PlayerStatusMetrics.batterySymbol(level: nil), "battery.0percent")
    }

    func testVideoSummaryUsesMeasuredRateAndFriendlyCodecNames() {
        let diagnostics = PlaybackDiagnostics(
            resolution: .init(width: 3840, height: 2160),
            observedBitrate: 9_800_000,
            videoCodec: "hvc1",
            frameRate: 29.97
        )
        XCTAssertEqual(PlayerStatusMetrics.videoSummary(diagnostics), "HEVC 2160p 30FPS 9.8 Mbps")

        XCTAssertEqual(
            PlayerStatusMetrics.videoSummary(
                PlaybackDiagnostics(
                    resolution: .init(width: 1920, height: 1080),
                    videoCodec: "avc1",
                    videoBitrate: 5_000_000
                )
            ),
            "H.264 1080p 5.0 Mbps"
        )
        XCTAssertNil(PlayerStatusMetrics.videoSummary(nil))
        XCTAssertNil(PlayerStatusMetrics.videoSummary(PlaybackDiagnostics()))
    }
}
