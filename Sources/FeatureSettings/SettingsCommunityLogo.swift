#if canImport(SwiftUI)
import CoreUI
import SwiftUI

public struct SettingsCommunityLogo: View {
    private let height: CGFloat

    public init(height: CGFloat) {
        self.height = height
    }

    public var body: some View {
        Image("DiscordLockup")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: height * Self.aspectRatio, maxHeight: height, alignment: .leading)
            .frame(height: height, alignment: .leading)
            .plozzForeground(.primary)
            .accessibilityHidden(true)
    }

    private static let aspectRatio: CGFloat = 635.303 / 96
}
#endif
