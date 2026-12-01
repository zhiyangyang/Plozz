import CoreModels
import EnginePlozzigen
import UIKit
import XCTest

/// Mode B: the production Plozzigen path against a local HTTP origin that
/// honours byte ranges, serving one fixed MP4.
///
/// Everything but the network is real: FFmpeg open/probe, segment planning,
/// fMP4 mux, the loopback server, AVPlayer and the first-frame latch. Optional
/// `PLOZZ_PLAYBACK_STARTUP_DELAY_MS` / `PLOZZ_PLAYBACK_STARTUP_CHUNK_BYTES`
/// shape the origin into a slow or chunked one without changing this code.
@MainActor
final class PlaybackStartupLocalRangeTests: XCTestCase {
    func testPerformanceLocalRangeStartup() async throws {
        let fixtures = try PlaybackStartupFixtures.require()
        // A Matroska source cannot be mounted by AVPlayer directly, so this is
        // the route the benchmark intends: FFmpeg open/probe, fMP4 HLS mux and
        // the loopback server. An MP4 that AVPlayer can open itself takes the
        // native path and is measured in Mode A instead.
        let file = fixtures.h264MKV
        let environment = ProcessInfo.processInfo.environment
        let delay = Int(environment["PLOZZ_PLAYBACK_STARTUP_DELAY_MS"] ?? "") ?? 0
        let chunk = Int(environment["PLOZZ_PLAYBACK_STARTUP_CHUNK_BYTES"] ?? "") ?? 65_536

        let server = try LocalTestHTTPServer { request in
            PlaybackStartupHTTP.response(
                for: request, file: file,
                headerDelay: .milliseconds(delay), delay: .milliseconds(delay),
                chunkSize: max(1_024, chunk)
            )
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let url = base.appendingPathComponent("source.mkv")

        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var request = PlaybackRequest(
            item: MediaItem(id: "startup-local-range", title: "Startup fixture", kind: .movie, runtime: 60),
            streamURL: url
        )
        // The production request always carries provider facts. Without them the
        // bounded remote-probe policy cannot apply, which would measure a path
        // the app never takes for a known H.264 delivery.
        request.sourceMetadata = MediaSourceMetadata(
            container: "mkv",
            fileSizeBytes: Int64(size),
            video: .init(codec: "h264", width: 1920, height: 1080, bitrate: 4_000_000, frameRate: 24),
            audio: .init(codec: "aac", channels: 2, sampleRate: 48_000, bitrate: 128_000)
        )
        request.startPosition = 0

        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        let relay = PlaybackStartupNetworkRelay()
        relay.start()
        defer { relay.stop() }
        let diagnosticsWereEnabled = HandoffDiagnostics.isEnabled
        HandoffDiagnostics.setEnabled(false)
        defer { HandoffDiagnostics.setEnabled(diagnosticsWereEnabled) }

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-local-range"
        ) { capture, _ in
            relay.select(capture)
            await server.resetCounters()
            let engine = try PlozzigenVideoEngine(readAheadPreference: { .automatic })
            PlaybackStartupLogging.capture(capture)
            engine.configureLiveOutput(.init(isAudible: false, suppressesDisplayMatching: true))
            let video = engine.makeVideoOutputView()
            video.frame = window.container.view.bounds
            window.container.view.addSubview(video)

            capture.mark("aether.load.start")
            let load = Task { await engine.load(request: request, startPosition: 0) }
            let deadline = ContinuousClock.now + .seconds(30)
            var failure: String?
            while ContinuousClock.now < deadline {
                if case .failed(let error) = engine.status {
                    failure = String(describing: error)
                    break
                }
                if engine.liveSnapshot.firstFrameReady { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            await load.value
            if failure == nil, case .failed(let error) = engine.status {
                failure = String(describing: error)
            }
            capture.mark("aether.load.end")
            let route = engine.liveSnapshot.route
            let firstFrame = capture.first("avplayer.first_frame")
                ?? capture.first("avplayer.layer.ready")
            engine.stop()
            await engine.drainTransport()
            video.removeFromSuperview()
            relay.select(nil)
            if let failure { throw PlaybackStartupFailure.itemFailed(failure) }
            guard firstFrame != nil else { throw PlaybackStartupFailure.noFirstFrame }

            var counters: [String: Int] = [:]
            counters["ffmpegOpenMs"] = PlaybackStartupMeasurement.delta(
                "ffmpeg.source.opened", "ffmpeg.open.end", in: capture
            ) ?? -1
            counters["ffmpegProbeMs"] = PlaybackStartupMeasurement.delta(
                "ffmpeg.probe.start", "ffmpeg.probe.end", in: capture
            ) ?? -1
            counters["aetherLoadMs"] = PlaybackStartupMeasurement.delta(
                "aether.load.start", "aether.load.end", in: capture
            ) ?? -1
            counters["hlsPlaylistMs"] = PlaybackStartupMeasurement.mark("hls.playlist.ready", in: capture)
            counters["hlsInitSegmentMs"] = PlaybackStartupMeasurement.mark("hls.init_segment.ready", in: capture)
            counters["hlsFirstSegmentMs"] = PlaybackStartupMeasurement.mark("hls.first_segment.ready", in: capture)
            counters["avplayerItemReadyMs"] = PlaybackStartupMeasurement.mark("avplayer.item.ready", in: capture)
            counters["firstFrameMs"] = PlaybackStartupMeasurement.mark("avplayer.first_frame", in: capture)
            counters["routeLocalHLS"] = route == .localHLS ? 1 : 0
            counters["routeNativeHLS"] = route == .nativeHLS ? 1 : 0
            counters["routeSoftware"] = route == .software ? 1 : 0
            counters["serverRequests"] = await server.requestCount
            counters["serverBytes"] = await server.bodyBytesSent
            return counters
        }
    }
}
