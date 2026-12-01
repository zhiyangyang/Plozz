import CoreModels
import Foundation

/// Choose the playback owner, not its decoder. Aether probes the actual stream
/// and owns native HLS, local remuxing, and software decoding.
///
/// Native-first is the default policy: a source AVPlayer can open directly goes
/// to `NativeVideoEngine`, which removes FFmpeg open/probe, the fMP4 mux and the
/// loopback server from the startup path. The measured simulator numbers behind
/// it: 409–469 ms direct against 1315–1651 ms through the engine for the same
/// Emby item. Anything the classifier cannot prove compatible stays on the
/// engine, and a native load failure swaps to Plozzigen through the existing
/// hand-off policy.
enum EngineSelection {
    static func route(
        request: PlaybackRequest,
        plozzigenAvailable: Bool,
        nativeFirst: Bool = false
    ) -> PlaybackEngineKind {
        if request.playbackSource?.requiresNetworkFileResolver == true {
            // Never hand a credential-scoped transport to a native URL loader.
            return .plozzigen
        }
        if request.streamingOptions != nil, request.isTranscoding, request.isManifestStream,
           request.negotiatedStreamingVideoCodec == .hevc {
            // This route owns the provider fMP4 empty-sdtp repair. Its custom
            // AVAsset resource loader cannot be attached to Aether's URL load.
            return .native
        }
        if let url = request.streamURL, url.isFileURL,
           url.pathExtension.lowercased() == "movpkg" {
            // AVAssetDownload packages are OS-managed assets. Legacy progressive
            // downloads can share this extension but are ordinary media files.
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory || !FileManager.default.fileExists(atPath: url.path) {
                return .native
            }
        }
        if nativeFirst, plozzigenAvailable, supportsNativeDirect(request) {
            return .native
        }
        return plozzigenAvailable ? .plozzigen : .native
    }

    /// Whether AVPlayer can open this delivery itself, with no engine ingest.
    ///
    /// Conservative by design: a source that cannot be classified stays on the
    /// engine. The native failure path already swaps back to Plozzigen while
    /// preserving the position, so a wrong guess costs a reload, not a failed
    /// playback.
    static func supportsNativeDirect(_ request: PlaybackRequest) -> Bool {
        guard !request.isTranscoding, !request.isManifestStream,
              request.streamingOptions?.forceTranscoding != true,
              isRemoteHTTP(request) else { return false }
        // The provider attaches a local-remux descriptor to every resolved
        // request, direct play included. It describes the original bytes, not a
        // decision, so it must not exclude the native route.
        guard let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              let video = metadata.video else { return false }
        let container = (metadata.container ?? "").lowercased()
        guard ["mp4", "mov", "m4v"].contains(container) else { return false }

        let codec = (video.codec ?? "").lowercased()
        let isH264 = ["h264", "avc", "avc1"].contains(codec)
        let isHEVC = ["hevc", "h265"].contains(codec)
        guard isH264 || isHEVC else { return false }
        if video.isInterlaced == true { return false }
        // AVPlayer cannot decode 10-bit H.264 in a direct file.
        if isH264, (video.bitDepth ?? 8) > 8 { return false }
        // AVPlayer only decodes HEVC tagged hvc1; hev1 plays audio with a black
        // picture. The engine re-tags it, so it must own that source.
        if isHEVC, (video.codecTag ?? "").lowercased() == "hev1" { return false }
        // Dolby Vision routing and conversion belong to the engine.
        if let profile = video.dolbyVisionProfile, profile > 0 { return false }
        let range = (video.videoRangeType ?? video.videoRange ?? "").lowercased()
        if range.contains("dovi") { return false }

        // Audio codecs AVPlayer carries in a direct MP4/MOV.
        let playableAudio: Set<String> = ["aac", "ac3", "eac3", "ec-3", "alac", "mp3"]
        guard request.audioTracks.allSatisfy({
            playableAudio.contains(($0.codec ?? "").lowercased())
        }) else { return false }

        // Any subtitle track makes NativeVideoEngine wrap the source in a
        // subtitle HLS composer, which reintroduces a local remux. Keep the
        // direct route clean; the engine handles subtitled sources.
        guard request.subtitleTracks.isEmpty else { return false }
        return true
    }

    private static func isRemoteHTTP(_ request: PlaybackRequest) -> Bool {
        if case .some(.authenticatedHTTP) = request.playbackSource { return true }
        guard let url = request.streamURL else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }
}
