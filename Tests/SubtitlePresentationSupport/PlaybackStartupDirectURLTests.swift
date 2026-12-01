import AppRuntime
import AVFoundation
import CoreModels
@testable import FeaturePlayback
import Foundation
import ProviderJellyfin
import UIKit
import XCTest

/// Stage 6 experiment: hand an Emby direct-play URL to AVPlayer and measure it
/// against the Plozzigen path, without changing any playback routing.
///
/// D1 serves the local H.264 fixture so the architecture itself is measurable on
/// the simulator. D2 uses the real Emby item; the simulator may not decode 4K
/// HEVC through AVPlayer, in which case the failure is recorded rather than
/// hidden. D3 measures the production resume anchor, D4 measures forward and
/// backward seeks after the picture is up.
@MainActor
final class PlaybackStartupDirectURLTests: XCTestCase {
    private struct Configuration: Decodable {
        struct Server: Decodable {
            let baseURL: URL
            let serverID: String
            let userID: String
            let tokenFile: String
            let itemID: String
            let mediaSourceID: String?
            /// Production resume anchor for this fixture, when the private
            /// configuration sets one. Absent means start at zero.
            let resumeSeconds: Double?
        }
        let servers: [String: Server]
    }

    private struct EmbyContext {
        let server: Configuration.Server
        let provider: JellyfinProvider
        let resolver: ManagedAuthenticatedHTTPResolver
    }

    // MARK: - Direct, local fixture

    func testPerformanceDirectLocalStartup() async throws {
        let fixtures = try PlaybackStartupFixtures.require()
        let file = fixtures.h264MP4
        let server = try LocalTestHTTPServer { request in
            PlaybackStartupHTTP.response(for: request, file: file)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let url = base.appendingPathComponent("source.mp4")

        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var request = PlaybackRequest(
            item: MediaItem(id: "direct-local", title: "Direct fixture", kind: .movie, runtime: 60),
            streamURL: url
        )
        request.sourceMetadata = MediaSourceMetadata(
            container: "mp4",
            fileSizeBytes: Int64(size),
            video: .init(codec: "h264", width: 1920, height: 1080, bitrate: 4_000_000, frameRate: 24),
            audio: .init(codec: "aac", channels: 2, sampleRate: 48_000, bitrate: 128_000)
        )
        request.startPosition = 0

        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        suppressHandoffDiagnostics()

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-direct-local"
        ) { capture, _ in
            await server.resetCounters()
            let engine = NativeVideoEngine(startsMuted: true)
            return try await self.exercise(
                engine: engine, request: request, window: window, capture: capture, server: server
            )
        }
    }

    // MARK: - Direct, local multi-audio

    func testPerformanceDirectLocalMultiAudioStartup() async throws {
        let fixtures = try PlaybackStartupFixtures.require()
        let file = fixtures.multiAudioMP4
        let server = try LocalTestHTTPServer { request in
            PlaybackStartupHTTP.response(for: request, file: file)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let url = base.appendingPathComponent("source.mp4")

        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var request = PlaybackRequest(
            item: MediaItem(id: "direct-multiaudio", title: "Direct multi-audio", kind: .movie, runtime: 60),
            streamURL: url
        )
        request.sourceMetadata = MediaSourceMetadata(
            container: "mp4",
            fileSizeBytes: Int64(size),
            video: .init(codec: "h264", width: 1920, height: 1080, bitrate: 4_000_000, frameRate: 24),
            audio: .init(codec: "aac", channels: 2, sampleRate: 48_000, bitrate: 96_000)
        )
        request.audioTracks = [
            .init(id: 0, kind: .audio, displayTitle: "English", language: "eng", codec: "aac", channels: 2),
            .init(id: 1, kind: .audio, displayTitle: "French", language: "fra", codec: "aac", channels: 2),
        ]
        XCTAssertEqual(
            EngineSelection.route(request: request, plozzigenAvailable: true, nativeFirst: true),
            .native,
            "A multi-audio MP4 with AAC tracks must remain eligible for the direct route"
        )

        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        suppressHandoffDiagnostics()

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-direct-local-multiaudio"
        ) { capture, _ in
            await server.resetCounters()
            let engine = NativeVideoEngine(startsMuted: true)
            return try await self.exerciseMultiAudio(
                engine: engine, request: request, window: window, capture: capture, server: server
            )
        }
    }

    // MARK: - Direct, real Emby
    func testPerformanceDirectEmbyStartup() async throws {
        let context = try embyContext()
        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        suppressHandoffDiagnostics()

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-direct-emby"
        ) { capture, _ in
            let request = try await self.playbackInfo(context, capture: capture)
            let engine = NativeVideoEngine(
                authenticatedHTTPResolver: context.resolver, startsMuted: true
            )
            var counters = try await self.exercise(
                engine: engine, request: request, window: window, capture: capture, server: nil
            )
            self.addEmbyCounters(&counters, request: request, capture: capture)
            return counters
        }
    }

    func testPerformanceDirectEmbyResumeStartup() async throws {
        let context = try embyContext()
        let resumeAt = context.server.resumeSeconds ?? 0
        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        suppressHandoffDiagnostics()

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-direct-emby-resume"
        ) { capture, _ in
            let request = try await self.playbackInfo(context, capture: capture)
            let engine = NativeVideoEngine(
                authenticatedHTTPResolver: context.resolver, startsMuted: true
            )
            var landed: TimeInterval = 0
            var counters = try await self.exercise(
                engine: engine, request: request, window: window, capture: capture, server: nil,
                startPosition: resumeAt,
                onFirstFrame: { landed = $0 }
            )
            self.addEmbyCounters(&counters, request: request, capture: capture)
            counters["requestedResumeMs"] = Int((resumeAt * 1_000).rounded())
            counters["landedResumeMs"] = Int((landed * 1_000).rounded())
            counters["resumeErrorMs"] = Int((abs(landed - resumeAt) * 1_000).rounded())
            return counters
        }
    }

    func testPerformanceDirectEmbySeekStartup() async throws {
        let context = try embyContext()
        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        suppressHandoffDiagnostics()

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-direct-emby-seek"
        ) { capture, _ in
            let request = try await self.playbackInfo(context, capture: capture)
            let engine = NativeVideoEngine(
                authenticatedHTTPResolver: context.resolver, startsMuted: true
            )
            var counters = try await self.exerciseSeek(
                engine: engine, request: request, window: window, capture: capture
            )
            self.addEmbyCounters(&counters, request: request, capture: capture)
            return counters
        }
    }

    // MARK: - Setup

    private func embyContext() throws -> EmbyContext {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_PLAYBACK_E2E_CONFIG"] else {
            throw XCTSkip("Run through tools/performance.py --playback-config with a private Emby configuration.")
        }
        let configuration = try JSONDecoder().decode(
            Configuration.self, from: Data(contentsOf: URL(fileURLWithPath: path))
        )
        guard let server = configuration.servers["emby"] else {
            throw PlaybackStartupFailure.unavailable
        }
        let token = try String(contentsOfFile: server.tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw PlaybackStartupFailure.unavailable }

        let session = UserSession(
            server: .init(
                id: server.serverID, name: "Direct benchmark",
                baseURL: server.baseURL, provider: .emby
            ),
            userID: server.userID,
            userName: "root",
            deviceID: "plozz-perf-lab-\(UUID().uuidString)",
            accessToken: token
        )
        let provider = JellyfinProvider(
            session: session, hybridEngineEnabled: true, playbackRequests: .init()
        )
        let resolver = ManagedAuthenticatedHTTPResolver()
        resolver.configure { _ in
            .init(
                provider: .emby,
                accountID: provider.accountID,
                credentialRevision: provider.credentialRevision,
                baseURL: server.baseURL,
                token: token,
                originProvider: provider
            )
        }
        return EmbyContext(server: server, provider: provider, resolver: resolver)
    }

    private func suppressHandoffDiagnostics() {
        let wasEnabled = HandoffDiagnostics.isEnabled
        HandoffDiagnostics.setEnabled(false)
        addTeardownBlock { HandoffDiagnostics.setEnabled(wasEnabled) }
    }

    private func playbackInfo(
        _ context: EmbyContext, capture: PlaybackStartupCapture
    ) async throws -> PlaybackRequest {
        capture.mark("emby.playback_info.start")
        let request = try await context.provider.playbackInfo(
            for: context.server.itemID,
            mediaSourceID: context.server.mediaSourceID,
            forceTranscode: false
        )
        capture.mark("emby.playback_info.end")
        try requireDirectRouting(request)
        print(
            "PLAYBACK_STARTUP direct transcode=\(request.isTranscoding) "
            + "manifest=\(request.isManifestStream)"
        )
        return request
    }

    /// The real provider request must be classified the same way the routing
    /// switch will classify it. This is the only place a resolved
    /// `.authenticatedHTTP` locator reaches the classifier; the unit tests use a
    /// plain URL.
    private func requireDirectRouting(_ request: PlaybackRequest) throws {
        let native = EngineSelection.route(
            request: request, plozzigenAvailable: true, nativeFirst: true
        )
        let engine = EngineSelection.route(
            request: request, plozzigenAvailable: true, nativeFirst: false
        )
        print("PLAYBACK_STARTUP direct route native=\(native) engine=\(engine)")
        guard native == .native else {
            throw PlaybackStartupFailure.itemFailed("native-first did not select native")
        }
        guard engine == .plozzigen else {
            throw PlaybackStartupFailure.itemFailed("default route did not select plozzigen")
        }
    }

    private func addEmbyCounters(
        _ counters: inout [String: Int], request: PlaybackRequest, capture: PlaybackStartupCapture
    ) {
        counters["playbackInfoMs"] = PlaybackStartupMeasurement.delta(
            "emby.playback_info.start", "emby.playback_info.end", in: capture
        ) ?? 0
        counters["transcoded"] = request.isTranscoding ? 1 : 0
        counters["manifest"] = request.isManifestStream ? 1 : 0
    }

    // MARK: - Exercise

    private func exercise(
        engine: NativeVideoEngine,
        request: PlaybackRequest,
        window: PlaybackStartupWindow,
        capture: PlaybackStartupCapture,
        server: LocalTestHTTPServer?,
        startPosition: TimeInterval = 0,
        onFirstFrame: ((TimeInterval) -> Void)? = nil
    ) async throws -> [String: Int] {
        capture.mark("native.engine.created")
        let view = engine.makeVideoOutputView()
        view.frame = window.container.view.bounds
        window.container.view.addSubview(view)

        capture.mark("native.load.start")
        let load = Task { await engine.load(request: request, startPosition: startPosition) }
        do {
            try await awaitFirstFrame(engine: engine, capture: capture)
        } catch {
            engine.stop()
            view.removeFromSuperview()
            throw error
        }
        await load.value
        onFirstFrame?(engine.currentTime)

        var counters = baseCounters(capture)
        if let server {
            counters["serverRequests"] = await server.requestCount
            counters["serverBytes"] = await server.bodyBytesSent
        }
        engine.stop()
        view.removeFromSuperview()
        return counters
    }

    private func exerciseMultiAudio(
        engine: NativeVideoEngine,
        request: PlaybackRequest,
        window: PlaybackStartupWindow,
        capture: PlaybackStartupCapture,
        server: LocalTestHTTPServer
    ) async throws -> [String: Int] {
        capture.mark("native.engine.created")
        let view = engine.makeVideoOutputView()
        view.frame = window.container.view.bounds
        window.container.view.addSubview(view)

        capture.mark("native.load.start")
        let load = Task { await engine.load(request: request, startPosition: 0) }
        do {
            try await awaitFirstFrame(engine: engine, capture: capture)
        } catch {
            engine.stop()
            view.removeFromSuperview()
            throw error
        }
        await load.value

        var counters = baseCounters(capture)
        guard let item = engine.underlyingPlayer?.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              group.options.count >= 2 else {
            engine.stop()
            view.removeFromSuperview()
            throw PlaybackStartupFailure.itemFailed("multi-audio group unavailable")
        }
        counters["audioTrackCount"] = group.options.count

        let target = group.options[1]
        let track = MediaTrack(
            id: 1, kind: .audio, displayTitle: target.displayName,
            language: target.extendedLanguageTag ?? target.locale?.identifier
        )
        var applied = 0
        var switchMs = 0
        capture.mark("native.audio.switch.start")
        engine.selectAudioTrack(track)
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if item.currentMediaSelection.selectedMediaOption(in: group) == target {
                applied = 1
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        capture.mark("native.audio.switch.applied")
        switchMs = PlaybackStartupMeasurement.delta(
            "native.audio.switch.start", "native.audio.switch.applied", in: capture
        ) ?? 0
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        counters["audioSelectedIndex"] = group.options.firstIndex(of: selected ?? target)
            .map { $0 + 1 } ?? 0
        counters["audioSwitchMs"] = switchMs
        counters["audioSwitchApplied"] = applied
        counters["serverRequests"] = await server.requestCount
        counters["serverBytes"] = await server.bodyBytesSent
        engine.stop()
        view.removeFromSuperview()
        return counters
    }

    private func exerciseSeek(
        engine: NativeVideoEngine,
        request: PlaybackRequest,
        window: PlaybackStartupWindow,
        capture: PlaybackStartupCapture
    ) async throws -> [String: Int] {
        capture.mark("native.engine.created")
        let view = engine.makeVideoOutputView()
        view.frame = window.container.view.bounds
        window.container.view.addSubview(view)

        capture.mark("native.load.start")
        let load = Task { await engine.load(request: request, startPosition: 0) }
        do {
            try await awaitFirstFrame(engine: engine, capture: capture)
        } catch {
            engine.stop()
            view.removeFromSuperview()
            throw error
        }
        await load.value
        guard let player = engine.underlyingPlayer, let item = player.currentItem else {
            engine.stop()
            view.removeFromSuperview()
            throw PlaybackStartupFailure.noFirstFrame
        }
        let output = AVPlayerItemVideoOutput(outputSettings: nil)
        item.add(output)
        defer { item.remove(output) }

        var counters = baseCounters(capture)
        for (name, target) in [("forward", 60.0), ("backward", 30.0)] {
            capture.mark("native.seek.\(name).start")
            await player.seek(
                to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero
            )
            capture.mark("native.seek.\(name).awaited")
            let deadline = ContinuousClock.now + .seconds(10)
            var sawFrame = false
            while ContinuousClock.now < deadline {
                if output.copyPixelBuffer(
                    forItemTime: item.currentTime(), itemTimeForDisplay: nil
                ) != nil {
                    sawFrame = true
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            capture.mark("native.seek.\(name).frame")
            counters["\(name)SeekMs"] = PlaybackStartupMeasurement.delta(
                "native.seek.\(name).start", "native.seek.\(name).frame", in: capture
            ) ?? 0
            counters["\(name)LandingErrorMs"] = Int(
                (abs(player.currentTime().seconds - target) * 1_000).rounded()
            )
            counters["\(name)SeekFrame"] = sawFrame ? 1 : 0
        }
        engine.stop()
        view.removeFromSuperview()
        return counters
    }

    private func awaitFirstFrame(
        engine: NativeVideoEngine, capture: PlaybackStartupCapture
    ) async throws {
        var sawReady = false
        var failure: String?
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if case .failed(let error) = engine.status {
                failure = String(describing: error)
                break
            }
            if let item = engine.underlyingPlayer?.currentItem {
                if item.status == .failed {
                    failure = item.error.map { String(describing: $0) } ?? "item failed"
                    break
                }
                if !sawReady, item.status == .readyToPlay {
                    sawReady = true
                    capture.mark("native.item.ready")
                }
            }
            if engine.hasPresentedVideoFrame {
                capture.mark("native.first_frame")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        if failure == nil, case .failed(let error) = engine.status {
            failure = String(describing: error)
        }
        if let failure { throw PlaybackStartupFailure.itemFailed(failure) }
        throw PlaybackStartupFailure.noFirstFrame
    }

    private func baseCounters(_ capture: PlaybackStartupCapture) -> [String: Int] {
        [
            "itemReadyMs": PlaybackStartupMeasurement.mark("native.item.ready", in: capture),
            "itemReadyObserved": capture.first("native.item.ready") == nil ? 0 : 1,
            "firstFrameMs": PlaybackStartupMeasurement.mark("native.first_frame", in: capture),
            "engineNative": 1,
        ]
    }
}
