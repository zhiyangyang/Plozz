import AetherEngine
import AVFoundation
import Foundation
import UIKit
import XCTest

// MARK: - Capture

/// One playback startup recorded on the monotonic clock.
///
/// The engine reports its own progress three ways: the `#361 startup` ladder,
/// the loopback server's request/response lines and `SourceNetworkDiagnostics`.
/// All three land here with the host's `systemUptime` at arrival, which is the
/// only clock shared by the host, the engine and the network stack.
final class PlaybackStartupCapture: @unchecked Sendable {
    struct Event: Sendable {
        let name: String
        let seconds: TimeInterval
    }

    private let lock = NSLock()
    private var start = ProcessInfo.processInfo.systemUptime
    private var events: [Event] = []
    private var requestCount = 0
    private var completedBytes: Int64 = 0
    private var completedRequests = Set<UUID>()
    private var sawFailure = false
    private var failureDetail: String?

    func begin() {
        lock.lock()
        start = ProcessInfo.processInfo.systemUptime
        events = []
        requestCount = 0
        completedBytes = 0
        completedRequests = []
        sawFailure = false
        failureDetail = nil
        lock.unlock()
    }

    func mark(_ name: String) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        events.append(Event(name: name, seconds: now - start))
        lock.unlock()
    }

    var started: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return start
    }

    func ingest(_ line: String) {
        let now = ProcessInfo.processInfo.systemUptime
        var found: [String] = []
        if line.contains("#361 startup "), let range = line.range(of: "#361 startup ") {
            let rest = line[range.upperBound...].split(separator: " ")
            if rest.count >= 2, rest[0].contains("/") {
                let checkpoint = String(rest[1])
                found.append("aether.checkpoint.\(checkpoint)")
                switch checkpoint {
                case "sourceOpened":
                    found.append("ffmpeg.source.opened")
                case "containerOpened":
                    found.append("ffmpeg.open.end")
                    found.append("ffmpeg.probe.start")
                case "streamsProbed":
                    found.append("ffmpeg.probe.end")
                case "ready":
                    found.append("avplayer.item.ready")
                case "presenting":
                    found.append("avplayer.first_frame")
                default:
                    break
                }
            }
        }
        if line.contains("[HLSLocalServer] ") {
            if let range = line.range(of: "[HLSLocalServer] -> ") {
                let rest = line[range.upperBound...]
                if rest.hasPrefix("200 ") {
                    let path = rest.dropFirst(4).split(separator: " ").first.map(String.init) ?? ""
                    if path.contains("master.m3u8") || path.contains("media.m3u8") {
                        found.append("hls.playlist.ready")
                    } else if path.contains("init.mp4") {
                        found.append("hls.init_segment.ready")
                    } else if path.contains(".m4s") {
                        if !path.contains("audio") {
                            found.append("hls.first_segment.ready")
                        }
                    }
                }
            }
            if let range = line.range(of: "[HLSLocalServer] ") {
                let rest = line[range.upperBound...]
                if rest.hasPrefix("GET ") || rest.hasPrefix("HEAD ") {
                    let path = rest.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    if path.contains("master.m3u8") || path.contains("media.m3u8") {
                        found.append("hls.playlist.request")
                    } else if path.contains("init.mp4") {
                        found.append("hls.init_segment.request")
                    } else if path.contains(".m4s") {
                        found.append("hls.segment.request")
                    }
                }
            }
        }
        if line.contains("[NativeAVPlayerHost]") {
            if line.contains("layer.isReadyForDisplay=true") {
                found.append("avplayer.layer.ready")
            } else if line.contains("layer.isReadyForDisplay=false") {
                found.append("avplayer.layer.unready")
            }
        }
        if line.contains("[AetherEngine] dispatch: ") {
            if line.hasSuffix("→ native") || line.hasSuffix("-> native") {
                found.append("aether.dispatch.native")
            } else if line.hasSuffix("→ software") || line.hasSuffix("-> software") {
                found.append("aether.dispatch.software")
            }
        }
        let lowered = line.lowercased()
        if lowered.contains("failed") || lowered.contains("error") || lowered.contains("watchdog") {
            if !lowered.contains("failed=0") {
                lock.lock()
                if failureDetail == nil { failureDetail = String(line.prefix(240)) }
                lock.unlock()
            }
        }
        guard !found.isEmpty else { return }
        lock.lock()
        for name in found { events.append(Event(name: name, seconds: now - start)) }
        lock.unlock()
    }

    func ingestNetwork(_ event: SourceNetworkDiagnostics.Event) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let offset = now - start
        events.append(Event(name: "net.\(event.role.rawValue).\(event.phase.rawValue)", seconds: offset))
        if event.phase == .response { requestCount += 1 }
        if event.phase == .completed, completedRequests.insert(event.requestID).inserted {
            completedBytes += event.bytes
        }
        if event.urlErrorCode != nil {
            sawFailure = true
            if failureDetail == nil { failureDetail = "network error \(event.urlErrorCode ?? -1)" }
        }
        lock.unlock()
    }

    func snapshot() -> (events: [Event], requests: Int, bytes: Int64, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        return (events, requestCount, completedBytes, failureDetail)
    }

    func first(_ name: String) -> TimeInterval? {
        snapshot().events.first { $0.name == name }?.seconds
    }
}

// MARK: - Engine log chaining

enum PlaybackStartupLogging {
    /// AetherEngine has one process-wide log handler; PlozzigenVideoEngine
    /// installs its own in `init`. Chain after constructing each engine so the
    /// host sink keeps working while the capture sees every line.
    static func capture(_ capture: PlaybackStartupCapture) {
        let previous = EngineLog.handler
        EngineLog.handler = { line in
            previous?(line)
            capture.ingest(line)
        }
    }

    static func captureNetwork(_ capture: PlaybackStartupCapture) -> (@Sendable (SourceNetworkDiagnostics.Event) -> Void)? {
        let previous = SourceNetworkDiagnostics.handler
        SourceNetworkDiagnostics.handler = { event in
            previous?(event)
            capture.ingestNetwork(event)
        }
        return previous
    }
}

/// `SourceNetworkDiagnostics.handler` is process-wide and is installed once per
/// test, while each measured sample owns a fresh capture. The relay points the
/// one handler at the sample currently being measured.
final class PlaybackStartupNetworkRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var current: PlaybackStartupCapture?
    private var previous: (@Sendable (SourceNetworkDiagnostics.Event) -> Void)?

    func start() {
        lock.lock()
        previous = SourceNetworkDiagnostics.handler
        lock.unlock()
        SourceNetworkDiagnostics.handler = { [weak self] event in
            guard let self else { return }
            self.lock.lock()
            let capture = self.current
            let previous = self.previous
            self.lock.unlock()
            previous?(event)
            capture?.ingestNetwork(event)
        }
    }

    func select(_ capture: PlaybackStartupCapture?) {
        lock.lock(); current = capture; lock.unlock()
    }

    func stop() {
        lock.lock()
        let previous = self.previous
        current = nil
        self.previous = nil
        lock.unlock()
        SourceNetworkDiagnostics.handler = previous
    }
}

// MARK: - Measurement

enum PlaybackStartupFailure: Error {
    case unavailable
    case itemFailed(String)
    case noFirstFrame
}

enum PlaybackStartupMeasurement {
    /// One measured run. `operation` returns host counters in milliseconds; the
    /// engine-derived events are read from the capture the caller filled.
    @MainActor
    static func run(
        test: XCTestCase,
        scenario: String,
        samples: Int = 10,
        operation: (PlaybackStartupCapture, Int) async throws -> [String: Int]
    ) async throws {
        try PerformanceProbe.requireEnabled()

        // Process-cold attempt: the first playback after launch, before any
        // warmup. Kept apart from the warm samples so the report can say which
        // one it is.
        let coldCapture = PlaybackStartupCapture()
        coldCapture.begin()
        let coldStart = ContinuousClock.now
        let coldCounters = try await operation(coldCapture, -1)
        let coldElapsed = milliseconds(coldStart.duration(to: .now))

        let warmupCapture = PlaybackStartupCapture()
        warmupCapture.begin()
        _ = try await operation(warmupCapture, 0)

        var recorded: [Sample] = []
        for index in 0..<samples {
            let before = try PerformanceProbe.usage()
            let capture = PlaybackStartupCapture()
            capture.begin()
            let start = ContinuousClock.now
            let counters = try await operation(capture, index + 1)
            let elapsed = milliseconds(start.duration(to: .now))
            let after = try PerformanceProbe.usage()
            let snapshot = capture.snapshot()
            var merged = counters
            if merged["networkRequests"] == nil { merged["networkRequests"] = snapshot.requests }
            if merged["networkBytes"] == nil { merged["networkBytes"] = Int(snapshot.bytes) }
            if let failure = snapshot.failure { print("PLAYBACK_STARTUP failure=\(failure)") }
            recorded.append(Sample(
                iteration: index,
                wallMilliseconds: elapsed,
                cpuMilliseconds: after.cpuMilliseconds - before.cpuMilliseconds,
                residentBytes: after.residentBytes,
                residentDeltaBytes: after.residentBytes - before.residentBytes,
                memory: try PerformanceProbe.memoryUsage(),
                counters: merged,
                events: snapshot.events.map {
                    EventRecord(name: $0.name, milliseconds: $0.seconds * 1_000)
                }
            ))
        }

        let report = Report(
            schema: 1, scenario: scenario, warmups: 1, samples: recorded,
            cold: ColdSample(
                wallMilliseconds: coldElapsed, counters: coldCounters,
                events: coldCapture.snapshot().events.map {
                    EventRecord(name: $0.name, milliseconds: $0.seconds * 1_000)
                }
            )
        )
        let data = try JSONEncoder().encode(report)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "plozz-performance-\(scenario).json"
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }

    /// Difference between the first occurrence of two named events, in ms.
    static func delta(
        _ from: String, _ to: String, in capture: PlaybackStartupCapture
    ) -> Int? {
        guard let start = capture.first(from), let end = capture.first(to), end >= start else { return nil }
        return Int(((end - start) * 1_000).rounded())
    }

    static func mark(_ name: String, in capture: PlaybackStartupCapture) -> Int {
        Int((capture.first(name) ?? 0) * 1_000)
    }

    private struct Sample: Encodable {
        let iteration: Int
        let wallMilliseconds: Double
        let cpuMilliseconds: Double
        let residentBytes: Int64
        let residentDeltaBytes: Int64
        let memory: [String: Int64]
        let counters: [String: Int]
        let events: [EventRecord]
    }

    private struct ColdSample: Encodable {
        let wallMilliseconds: Double
        let counters: [String: Int]
        let events: [EventRecord]
    }

    private struct EventRecord: Encodable {
        let name: String
        let milliseconds: Double
    }

    private struct Report: Encodable {
        let schema: Int
        let scenario: String
        let warmups: Int
        let samples: [Sample]
        let cold: ColdSample
    }
}

// MARK: - Fixtures

struct PlaybackStartupFixtures {
    let root: URL

    var h264MP4: URL { root.appendingPathComponent("h264-1080p-aac.mp4") }
    var h264MKV: URL { root.appendingPathComponent("h264-1080p-aac.mkv") }
    var hevcMKV: URL { root.appendingPathComponent("hevc-1080p-aac.mkv") }
    var multiAudioMKV: URL { root.appendingPathComponent("h264-multiaudio.mkv") }
    var multiAudioMP4: URL { root.appendingPathComponent("h264-multiaudio.mp4") }
    var subtitlesMKV: URL { root.appendingPathComponent("h264-subtitles.mkv") }
    var hlsPlaylist: URL { root.appendingPathComponent("hls/index.m3u8") }

    static func require() throws -> PlaybackStartupFixtures {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_PLAYBACK_FIXTURES"], !path.isEmpty else {
            throw XCTSkip("Set PLOZZ_PLAYBACK_FIXTURES to the directory built by tools/generate-playback-fixtures.py.")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        for file in ["h264-1080p-aac.mp4", "h264-1080p-aac.mkv", "hevc-1080p-aac.mkv",
                     "h264-multiaudio.mkv", "h264-multiaudio.mp4", "h264-subtitles.mkv",
                     "hls/index.m3u8"] {
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path) else {
                throw XCTSkip("Missing playback fixture \(file); run tools/generate-playback-fixtures.py.")
            }
        }
        return PlaybackStartupFixtures(root: root)
    }
}

// MARK: - Host window

/// A real keyed window in the host app's scene. `AVPlayerLayer.isReadyForDisplay`
/// is only meaningful once the layer is on screen, so every mode mounts one.
@MainActor
final class PlaybackStartupWindow {
    let window: UIWindow
    let container: UIViewController
    private let previous: UIWindow?

    init() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        var scene: UIWindowScene?
        while ContinuousClock.now < deadline {
            scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
            if scene != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let scene else { throw FixtureError.noScene }
        previous = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        container = UIViewController()
        window.rootViewController = container
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKeyAndVisible()
    }

    enum FixtureError: Error { case noScene, timedOut }
}

// MARK: - HTTP helpers

enum PlaybackStartupHTTP {
    static func contentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8": "application/vnd.apple.mpegurl"
        case "mp4", "m4s": "video/mp4"
        case "ts": "video/mp2t"
        default: "application/octet-stream"
        }
    }

    /// Byte-range aware response for an on-disk file, matching what an Emby
    /// direct-play origin returns.
    static func response(
        for request: String, file: URL, headerDelay: Duration = .zero, delay: Duration = .zero,
        chunkSize: Int = 65_536
    ) -> LocalTestHTTPServer.Response {
        let contentType = contentType(for: file)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return .init(status: 404)
        }
        let header = request.components(separatedBy: "\r\n").first {
            $0.lowercased().hasPrefix("range: bytes=")
        }
        guard let header else {
            return .init(
                file: file, headers: ["Content-Type": contentType, "Accept-Ranges": "bytes"],
                headerDelay: headerDelay, delay: delay, chunkSize: chunkSize
            )
        }
        let bounds = header.dropFirst("range: bytes=".count)
            .split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let first = Int(bounds[0]), first >= 0, first < size else {
            return .init(status: 416, headers: ["Content-Range": "bytes */\(size)"])
        }
        let last = min(Int(bounds[1]) ?? (size - 1), size - 1)
        guard last >= first else {
            return .init(status: 416, headers: ["Content-Range": "bytes */\(size)"])
        }
        return .init(
            file: file, status: 206,
            headers: ["Content-Type": contentType, "Accept-Ranges": "bytes",
                      "Content-Range": "bytes \(first)-\(last)/\(size)"],
            headerDelay: headerDelay, delay: delay, range: first..<(last + 1), chunkSize: chunkSize
        )
    }

    /// Path of the first request line, without query or leading slash.
    static func path(in request: String) -> String? {
        guard let line = request.split(separator: "\r\n").first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        return parts[1].split(separator: "?").first.map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
    }
}
