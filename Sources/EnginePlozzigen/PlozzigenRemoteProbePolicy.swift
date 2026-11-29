import AetherEngine
import CoreModels
import Foundation

enum PlozzigenRemoteProbePolicy {
    static func apply(to options: inout LoadOptions, request: PlaybackRequest, url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              !request.isTranscoding, !request.isManifestStream,
              let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              let video = metadata.video,
              (video.width ?? 0) > 0, (video.height ?? 0) > 0 else { return false }
        let container = metadata.container?.lowercased() ?? ""
        let codec = video.codec?.lowercased() ?? ""
        let isAV1Matroska = ["mkv", "matroska", "webm"].contains(container)
            && codec == "av1"
        // A plain H.264/AVC delivery with declared facts needs only the head of
        // the container. The 50 MB / 60 s default is a local-disk budget; on a
        // remote file it can spend hundreds of milliseconds before the engine has
        // everything it needs. Embedded subtitles keep the full scan because a
        // sparse ASS/PGS track may not resolve inside this window.
        let hasEmbeddedSubtitles = request.subtitleTracks.contains { !$0.isExternal }
        let isPlainAVC = ["mp4", "mov", "m4v", "mkv", "matroska", "webm"].contains(container)
            && ["h264", "avc", "avc1"].contains(codec)
            && !hasEmbeddedSubtitles
        guard isAV1Matroska || isPlainAVC else { return false }
        // The completeness check below retries the full probe when this window
        // misses a declared video/audio fact, so an unusual file fails open.
        options.probesize = 2 * 1024 * 1024
        options.maxAnalyzeDuration = 2 * 1_000_000
        return true
    }

    static func isComplete(_ probe: SourceProbe?, for request: PlaybackRequest) -> Bool {
        guard let probe, probe.videoCodecID != 0, probe.videoWidth > 0, probe.videoHeight > 0,
              let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              let video = metadata.video,
              probe.videoCodecName?.lowercased() == video.codec?.lowercased(),
              Int(probe.videoWidth) == video.width, Int(probe.videoHeight) == video.height else {
            return false
        }
        if metadata.audio != nil && probe.audioTracks.isEmpty { return false }
        if let selected = request.preferredAudioTrackID,
           !probe.audioTracks.contains(where: { $0.id == selected }) { return false }
        guard probe.audioTracks.allSatisfy({
            !$0.codec.isEmpty && $0.channels > 0 && $0.sampleRate > 0
        }) else { return false }
        let expectedAudio = request.audioTracks.filter { !$0.isExternal }
        let expectedSubtitles = request.subtitleTracks.filter { !$0.isExternal }
        return expectedAudio.allSatisfy { expected in
            probe.audioTracks.contains { $0.id == expected.id }
        } && expectedSubtitles.allSatisfy { expected in
            probe.subtitleTracks.contains {
                $0.id == expected.id && !$0.codec.isEmpty
                    && (!["ass", "ssa"].contains($0.codec) || $0.assHeader?.isEmpty == false)
            }
        }
    }
}
