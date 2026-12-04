import Foundation

/// Per-library shape for the ordinary Browse grid. Collection libraries keep
/// their separate cover-layout preference; this applies to movies, series and
/// videos shown directly in a library.
public enum LibraryBrowseCardLayout: String, Codable, CaseIterable, Sendable {
    case poster
    case landscape

    public static let `default`: Self = .poster

    public var title: LocalizedStringResource {
        switch self {
        case .poster: "Posters"
        case .landscape: "Landscape"
        }
    }

    public var style: LibrarySection.Style {
        switch self {
        case .poster: .poster
        case .landscape: .landscape
        }
    }
}
