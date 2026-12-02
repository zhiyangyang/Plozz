import CoreGraphics
import Foundation

/// Pure geometry for the video-area seek drag: how far one full-width drag
/// travels, where it lands, and which axis owns a diagonal gesture.
public enum PlayerTouchSeekDrag {
    public enum Axis: Equatable, Sendable {
        case horizontal
        case vertical
    }

    /// Points a drag must travel before it commits to an axis. Kept small: a
    /// UIPanGestureRecognizer already waits for its own movement threshold
    /// before asking `shouldBegin`, and a 12 pt floor there made short drags
    /// never recognize at all.
    public static let deadZone: CGFloat = 4

    /// One full-width drag covers this much of the title. 4% keeps a short
    /// episode precise and a long film reachable; the floor stops a short clip
    /// from moving a few seconds per screen, and the ceiling stops a 2.5 h film
    /// from jumping six minutes per screen.
    public static func span(duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite, duration > 0 else { return 60 }
        return min(max(duration * 0.04, 60), 180)
    }

    /// The target for a horizontal translation fraction (`-1...1` is one
    /// screen), clamped to the playable range.
    public static func target(
        base: TimeInterval, fraction: Double, duration: TimeInterval
    ) -> TimeInterval {
        guard duration.isFinite, duration > 0, base.isFinite, fraction.isFinite else { return 0 }
        let proposed = base + fraction * span(duration: duration)
        return min(max(proposed, 0), duration)
    }

    public static func fraction(
        translationX: CGFloat, width: CGFloat
    ) -> Double {
        guard width.isFinite, width > 0, translationX.isFinite else { return 0 }
        return min(max(Double(translationX / width), -1), 1)
    }

    /// Which gesture owns a drag once it passes the dead zone. A seek needs a
    /// horizontal gesture; a level needs a vertical one. With only one mode
    /// available the other axis is ignored rather than borrowed.
    public static func axis(
        translation: CGSize, canSeek: Bool, levelsEnabled: Bool
    ) -> Axis? {
        guard translation.width.isFinite, translation.height.isFinite else { return nil }
        let dx = abs(translation.width)
        let dy = abs(translation.height)
        guard max(dx, dy) >= deadZone else { return nil }
        if canSeek, levelsEnabled {
            if dx >= dy * 1.25 { return .horizontal }
            if dy >= dx * 1.25 { return .vertical }
            return nil
        }
        if canSeek { return dx >= dy ? .horizontal : nil }
        if levelsEnabled { return dy >= dx ? .vertical : nil }
        return nil
    }
}
