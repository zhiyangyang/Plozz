import Foundation

public enum PlaybackVersionSelectionMode: String, Codable, CaseIterable, Sendable {
    case askEveryTime
    case automatic
    case bestResolution
    case bestBitrate
    case serverOrder

    /// Modes offered in Settings. `askEveryTime` remains decodable for old
    /// profiles but playback no longer presents a chooser; it falls back to
    /// automatic selection.
    public static let settingsCases: [Self] = [
        .automatic, .bestResolution, .bestBitrate, .serverOrder
    ]

    public var title: LocalizedStringResource {
        switch self {
        case .askEveryTime: "Ask every time"
        case .automatic: "Choose automatically"
        case .bestResolution: "Maximum resolution"
        case .bestBitrate: "Video bitrate"
        case .serverOrder: "Use first from server"
        }
    }

    /// Old profiles that still hold `.askEveryTime` behave as automatic now
    /// that the player no longer presents a choice.
    public var resolvedForSilentSelection: Self {
        self == .askEveryTime ? .automatic : self
    }

    /// Modes that let the detail page/preparation work with a specific file
    /// rather than always taking the server's first entry.
    public var allowsMultipleVersions: Bool {
        resolvedForSilentSelection != .serverOrder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        if value == "rememberChoice" {
            self = .automatic
        } else if let mode = Self(rawValue: value) {
            self = mode
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown version selection mode")
        }
    }
}
