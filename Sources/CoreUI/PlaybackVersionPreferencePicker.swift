#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct PlaybackVersionPreferencePicker: View {
    @Bindable private var model: PlaybackSettingsModel

    public init(model: PlaybackSettingsModel) { self.model = model }

    /// Nil (never configured) and legacy `askEveryTime` both present as
    /// Automatic: playback no longer opens a chooser.
    private var selection: Binding<PlaybackVersionSelectionMode> {
        Binding(
            get: { (model.settings.versionSelectionMode ?? .automatic).resolvedForSilentSelection },
            set: { model.settings.versionSelectionMode = $0 }
        )
    }

    public var body: some View {
        HStack {
            Picker("Version selection", selection: selection) {
                ForEach(PlaybackVersionSelectionMode.settingsCases, id: \.self) { mode in
                    mode.settingsLabel.tag(mode)
                }
            }
            .accessibilityIdentifier("playback-version-selection")
            if selection.wrappedValue == .automatic {
                AutomaticVersionInfoButton()
            }
        }
        .accessibilityElement(children: .contain)
    }
}

extension PlaybackVersionSelectionMode {
    /// Existing catalog keys keep the mode labels translated: "Maximum
    /// resolution" and a composed "Maximum" + "Bitrate". The enum's own
    /// `title` remains the canonical English source for other consumers.
    var settingsLabel: Text {
        switch self {
        case .bestBitrate:
            Text("Maximum") + Text(verbatim: " ") + Text("Bitrate")
        default:
            Text(title)
        }
    }
}
#endif
