#if os(iOS)
import Darwin
import Foundation
import Observation

/// Pure math for the device's physical-network throughput. Keeping the byte
/// delta and smoothing out of the reader lets tests cover counter resets and
/// zero intervals without a live interface.
public enum NetworkSpeedMath {
    public static func bytesPerSecond(
        previous: UInt64, current: UInt64, interval: TimeInterval
    ) -> Double {
        guard interval.isFinite, interval > 0, current >= previous else { return 0 }
        return Double(current - previous) / interval
    }

    /// A small exponential average keeps the status line readable instead of
    /// flickering between packet-sized samples.
    public static func smoothed(
        previous: Double, current: Double, factor: Double = 0.35
    ) -> Double {
        guard previous.isFinite, previous >= 0, current.isFinite, current >= 0 else { return 0 }
        let factor = min(max(factor, 0), 1)
        return previous + (current - previous) * factor
    }
}

/// Received-byte counters for one interface, separated from `getifaddrs` so the
/// interface filter has a deterministic unit test.
public struct NetworkSpeedInterface: Equatable, Sendable {
    public let name: String
    public let receivedBytes: UInt64
    public let isUp: Bool
    public let isLoopback: Bool

    public init(name: String, receivedBytes: UInt64, isUp: Bool, isLoopback: Bool) {
        self.name = name
        self.receivedBytes = receivedBytes
        self.isUp = isUp
        self.isLoopback = isLoopback
    }
}

public enum NetworkSpeedReader {
    /// Only physical interfaces count. Loopback is the simulator's own HLS
    /// server, and AWDL/LLW/VPN tunnels would count the same bytes twice.
    public static func isPhysicalInterface(_ name: String) -> Bool {
        if name.hasPrefix("en") {
            return Int(name.dropFirst(2)) != nil
        }
        if name.hasPrefix("pdp_ip") {
            return Int(name.dropFirst(6)) != nil
        }
        return false
    }

    public static func downloadedBytes(from interfaces: [NetworkSpeedInterface]) -> UInt64 {
        interfaces.reduce(UInt64(0)) { total, interface in
            guard interface.isUp, !interface.isLoopback,
                  isPhysicalInterface(interface.name) else { return total }
            return total &+ interface.receivedBytes
        }
    }

    public static func read() -> [NetworkSpeedInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var result: [NetworkSpeedInterface] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_LINK),
                  let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self)
            else { continue }
            result.append(NetworkSpeedInterface(
                name: String(cString: current.pointee.ifa_name),
                receivedBytes: UInt64(data.pointee.ifi_ibytes),
                isUp: (flags & IFF_UP) != 0,
                isLoopback: (flags & IFF_LOOPBACK) != 0
            ))
        }
        return result
    }
}

/// Samples physical download bytes and publishes a smoothed MB/s value for the
/// player chrome. One instance lives with the player presentation; the first
/// sample lands after 250 ms so the loading spinner doesn't open with a dash.
@MainActor
@Observable
public final class DeviceNetworkSpeedMonitor {
    public private(set) var bytesPerSecond: Double = 0

    public var formatted: String {
        PlayerStatusMetrics.networkRate(bytesPerSecond: bytesPerSecond)
    }

    @ObservationIgnored private let readInterfaces: @MainActor () -> [NetworkSpeedInterface]
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var baseline: (bytes: UInt64, instant: ContinuousClock.Instant)?
    @ObservationIgnored private var hasSample = false

    public init(
        readInterfaces: @escaping @MainActor () -> [NetworkSpeedInterface] = NetworkSpeedReader.read,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.readInterfaces = readInterfaces
        self.now = now
    }

    public func start() {
        guard task == nil else { return }
        baseline = (NetworkSpeedReader.downloadedBytes(from: readInterfaces()), now())
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                while !Task.isCancelled {
                    self?.sample()
                    try await Task.sleep(for: .seconds(1))
                }
            } catch {
                // Cancellation is how `stop()` ends the loop.
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        baseline = nil
        hasSample = false
        bytesPerSecond = 0
    }

    private func sample() {
        let current = NetworkSpeedReader.downloadedBytes(from: readInterfaces())
        let instant = now()
        defer { baseline = (current, instant) }
        guard let baseline else { return }
        let interval = baseline.instant.duration(to: instant)
        let seconds = Double(interval.components.seconds)
            + Double(interval.components.attoseconds) / 1_000_000_000_000_000_000
        let raw = NetworkSpeedMath.bytesPerSecond(
            previous: baseline.bytes, current: current, interval: seconds
        )
        if hasSample {
            bytesPerSecond = NetworkSpeedMath.smoothed(previous: bytesPerSecond, current: raw)
        } else {
            // The first measurement is the actual rate, not 35% of it.
            bytesPerSecond = raw
            hasSample = true
        }
    }
}
#endif
