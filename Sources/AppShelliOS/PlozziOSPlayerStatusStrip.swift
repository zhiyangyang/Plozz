#if os(iOS)
import CoreModels
import FeaturePlayback
import Observation
import SwiftUI
import UIKit

/// Live battery readings for the player's status strip. Monitoring is enabled
/// only while the strip is on screen and the previous device-wide flag is
/// restored afterwards, so this does not change behaviour elsewhere in the app.
@MainActor
@Observable
final class PlozziOSBatteryStatus {
    private(set) var level: Float?
    private(set) var isCharging = false

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var wasMonitoring = false

    func start() {
        guard observers.isEmpty else { return }
        let device = UIDevice.current
        wasMonitoring = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        refresh()

        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            },
            center.addObserver(
                forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            },
        ]
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        UIDevice.current.isBatteryMonitoringEnabled = wasMonitoring
        wasMonitoring = false
    }

    private func refresh() {
        let device = UIDevice.current
        level = device.batteryLevel >= 0 ? device.batteryLevel : nil
        switch device.batteryState {
        case .charging, .full: isCharging = true
        default: isCharging = false
        }
    }
}

/// The top status line borrowed from the reference layout: clock, live stream
/// rate, the title, and the device battery. It hides and shows with the rest of
/// the player chrome.
struct PlozziOSPlayerStatusStrip: View {
    let title: String  // l10n:content — provider-supplied media title, never translated
    /// Production passes the monitor so only this strip observes the one-second
    /// samples. Fixed values keep previews and tests deterministic.
    var networkSpeed: DeviceNetworkSpeedMonitor?
    var fixedBytesPerSecond: Double?
    var usesCompactLayout = false

    @State private var battery = PlozziOSBatteryStatus()

    private var resolvedBytesPerSecond: Double? {
        if let fixedBytesPerSecond { return fixedBytesPerSecond }
        return networkSpeed?.bytesPerSecond
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text(PlayerStatusMetrics.clock(date: context.date))
                        .monospacedDigit()
                        .accessibilityIdentifier("player-status-time")
                    if !usesCompactLayout {
                        Text(PlayerStatusMetrics.networkRate(bytesPerSecond: resolvedBytesPerSecond))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.72))
                            .accessibilityLabel(Text("Network speed"))
                            .accessibilityValue(
                                Text(PlayerStatusMetrics.networkRate(bytesPerSecond: resolvedBytesPerSecond))
                            )
                            .accessibilityIdentifier("player-status-rate")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 12)

                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 560)
                    .accessibilityIdentifier("player-status-title")

                Spacer(minLength: 12)

                HStack(spacing: 5) {
                    if !usesCompactLayout {
                        Text(PlayerStatusMetrics.batteryPercent(level: battery.level))
                            .monospacedDigit()
                    }
                    ZStack {
                        Image(systemName: PlayerStatusMetrics.batterySymbol(level: battery.level))
                        if battery.isCharging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 7, weight: .bold))
                        }
                    }
                    .foregroundStyle(battery.isCharging ? .green : .white.opacity(0.92))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Battery"))
                .accessibilityValue(Text(PlayerStatusMetrics.batteryPercent(level: battery.level)))
                .accessibilityIdentifier("player-status-battery")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white.opacity(0.92))
            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
        }
        .onAppear { battery.start() }
        .onDisappear { battery.stop() }
    }
}
#endif
