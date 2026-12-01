import AVFoundation
import UIKit
import XCTest

/// Mode C: a fixed, already-encoded fMP4 HLS playlist served from 127.0.0.1.
///
/// This is the floor for the AVPlayer half of a startup: no FFmpeg, no remux,
/// no probe. It answers "how long does AVPlayer take to put a picture up when
/// the playlist and segments are already on disk", which a slower overall
/// result can then be attributed against.
@MainActor
final class PlaybackStartupFixedHLSTests: XCTestCase {
    func testPerformanceFixedHLSStartup() async throws {
        let fixtures = try PlaybackStartupFixtures.require()
        let directory = fixtures.root.appendingPathComponent("hls", isDirectory: true)
        let server = try LocalTestHTTPServer { request in
            guard let path = PlaybackStartupHTTP.path(in: request), !path.isEmpty else {
                return .init(status: 400)
            }
            let file = directory.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: file.path) else { return .init(status: 404) }
            return PlaybackStartupHTTP.response(for: request, file: file)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let playlist = base.appendingPathComponent("index.m3u8")

        let window = try await PlaybackStartupWindow()
        defer { window.close() }

        try await PlaybackStartupMeasurement.run(
            test: self, scenario: "playback-startup-fixed-hls"
        ) { capture, _ in
            capture.begin()
            await server.resetCounters()
            let item = AVPlayerItem(asset: AVURLAsset(url: playlist))
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            let layer = AVPlayerLayer(player: player)
            layer.frame = window.container.view.bounds
            layer.videoGravity = .resizeAspect
            window.container.view.layer.addSublayer(layer)
            capture.mark("avplayer.item.created")
            let readyObservation = item.observe(\.status, options: [.new]) { item, _ in
                if item.status == .readyToPlay { capture.mark("avplayer.item.ready") }
            }
            defer { readyObservation.invalidate() }
            player.play()
            capture.mark("avplayer.play.called")

            var sawReady = false
            var sawFrame = false
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline {
                if item.status == .failed {
                    throw PlaybackStartupFailure.itemFailed(
                        item.error.map { String(describing: $0) } ?? "failed"
                    )
                }
                if !sawReady, item.status == .readyToPlay {
                    sawReady = true
                    capture.mark("avplayer.item.ready")
                }
                if layer.isReadyForDisplay {
                    sawFrame = true
                    capture.mark("avplayer.first_frame")
                    break
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            player.pause()
            layer.removeFromSuperlayer()
            guard sawFrame else { throw PlaybackStartupFailure.noFirstFrame }

            var counters: [String: Int] = [:]
            counters["avplayerItemReadyMs"] = PlaybackStartupMeasurement.mark("avplayer.item.ready", in: capture)
            counters["itemReadyObserved"] = capture.first("avplayer.item.ready") == nil ? 0 : 1
            counters["firstFrameMs"] = PlaybackStartupMeasurement.mark("avplayer.first_frame", in: capture)
            counters["serverRequests"] = await server.requestCount
            counters["serverBytes"] = await server.bodyBytesSent
            return counters
        }
    }
}
