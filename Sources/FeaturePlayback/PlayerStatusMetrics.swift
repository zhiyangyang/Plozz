import CoreModels
import Foundation

/// Pure formatting for the player's top status strip and its compact
/// diagnostics line. Kept out of the SwiftUI view so the locale-sensitive
/// clock, battery buckets and byte-rate conversion are unit-testable without
/// a window or a device.
public enum PlayerStatusMetrics {
    public static let placeholder = "—"

    /// The device's physical-network download rate. Zero is a real reading (no
    /// traffic), so it stays `0.0 MB/s` instead of the unavailable placeholder.
    public static func networkRate(bytesPerSecond: Double?) -> String {  // l10n:content — technical rate, never translated
        guard let bytesPerSecond, bytesPerSecond.isFinite, bytesPerSecond >= 0 else {
            return "0.0 MB/s"
        }
        let megabytes = bytesPerSecond / 1_000_000
        if megabytes < 0.1 {
            return megabytes == 0 ? "0.0 MB/s" : String(format: "%.2f MB/s", megabytes)
        }
        return String(format: "%.1f MB/s", megabytes)
    }

    /// Short clock text in the user's locale, e.g. `17:26` or `5:26 PM`.
    public static func clock(
        date: Date,
        locale: Locale = .current,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted, time: .shortened,
                locale: locale, calendar: calendar, timeZone: timeZone
            )
        )
    }

    public static func batteryPercent(level: Float?) -> String {
        guard let level, level.isFinite, level >= 0 else { return placeholder }
        return "\(Int((min(level, 1) * 100).rounded()))%"
    }

    /// The nearest SF Symbol battery bucket. Charging is drawn as a separate
    /// bolt overlay so it works on every symbol set.
    public static func batterySymbol(level: Float?) -> String {
        guard let level, level.isFinite, level >= 0 else { return "battery.0percent" }
        switch level {
        case ..<0.13: return "battery.0percent"
        case ..<0.38: return "battery.25percent"
        case ..<0.63: return "battery.50percent"
        case ..<0.88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    /// One line of codec / resolution / frame rate / measured bitrate for the
    /// diagnostics row above the timeline, e.g. `HEVC 2160p 29FPS 9.8 Mbps`.
    public static func videoSummary(_ diagnostics: PlaybackDiagnostics?) -> String? {
        guard let diagnostics else { return nil }
        var parts: [String] = []
        if let codec = codecName(diagnostics.videoCodec) {
            parts.append(codec)
        }
        if let resolution = diagnostics.resolution, resolution.height > 0 {
            parts.append("\(resolution.height)p")
        }
        if let frameRate = diagnostics.frameRate, frameRate.isFinite, frameRate > 0 {
            parts.append("\(Int(frameRate.rounded()))FPS")
        }
        let bitrate = diagnostics.observedBitrate ?? diagnostics.videoBitrate
        if let bitrate, bitrate.isFinite, bitrate > 0 {
            parts.append(PlaybackDiagnostics.formatBitrate(bitrate))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func codecName(_ raw: String?) -> String? {  // l10n:content — codec brand/format names (HEVC, H.264, Dolby Vision, ...), never translated
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "hevc", "hvc1", "hev1": return "HEVC"
        case "h264", "avc1", "avc3": return "H.264"
        case "av1", "av01": return "AV1"
        case "vp9", "vp09": return "VP9"
        case "dvh1", "dvhe", "dav1", "dvav": return "Dolby Vision"  // l10n:content — brand/format name, never translated
        default: return raw.uppercased()
        }
    }
}
