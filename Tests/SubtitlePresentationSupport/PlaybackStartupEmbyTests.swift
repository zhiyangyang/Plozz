import AppRuntime
import CoreModels
import EnginePlozzigen
import FeaturePlayback
import Foundation
import ProviderJellyfin
import UIKit
import XCTest

/// Mode A: the real Emby server, the production provider adapter and the
/// production Plozzigen engine.
///
/// Opt-in only: the test skips unless `PLOZZ_PLAYBACK_E2E_CONFIG` points at the
/// private configuration staged by `tools/performance.py --playback-config`.
/// That file carries a `tokenFile` (mode 600) rather than the credential.
@MainActor
final class PlaybackStartupEmbyTests: XCTestCase {
    private struct Configuration: Decodable {
        struct Server: Decodable {
            let baseURL: URL
            let serverID: String
            let userID: String
            let tokenFile: String
            let itemID: String
            let mediaSourceID: String?
        }
        let servers: [String: Server]
    }

    func testPerformanceEmbyStartup() async throws {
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
                id: server.serverID, name: "Startup benchmark",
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

        let window = try await PlaybackStartupWindow()
        defer { window.close() }
        let relay = PlaybackStartupNetworkRelay()
        relay.start()
        defer { relay.stop() }
        let diagnosticsWereEnabled = HandoffDiagnostics.isEnabled
        HandoffDiagnostics.setEnabled(false)
        defer { HandoffDiagnostics.setEnabled(diagnosticsWereEnabled) }

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-emby"
        ) { capture, _ in
            relay.select(capture)
            capture.mark("emby.playback_info.start")
            let request = try await provider.playbackInfo(
                for: server.itemID, mediaSourceID: server.mediaSourceID, forceTranscode: false
            )
            capture.mark("emby.playback_info.end")
            print(
                "PLAYBACK_STARTUP emby transcode=\(request.isTranscoding) "
                + "manifest=\(request.isManifestStream) "
                + "source=\(String(describing: request.playbackSource != nil))"
            )

            let engine = try PlozzigenVideoEngine(authenticatedHTTPResolver: resolver)
            PlaybackStartupLogging.capture(capture)
            engine.configureLiveOutput(.init(isAudible: false, suppressesDisplayMatching: true))
            let video = engine.makeVideoOutputView()
            video.frame = window.container.view.bounds
            window.container.view.addSubview(video)

            capture.mark("aether.load.start")
            let load = Task { await engine.load(request: request, startPosition: 0) }
            let deadline = ContinuousClock.now + .seconds(45)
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
            counters["playbackInfoMs"] = PlaybackStartupMeasurement.delta(
                "emby.playback_info.start", "emby.playback_info.end", in: capture
            ) ?? -1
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
            return counters
        }
    }
}
