import Foundation

/// Keeps the bring-up cover up until the media clock has actually advanced.
///
/// `AVPlayer.timeControlStatus == .playing` can become true while the audio
/// route or decoder is still starting, leaving the picture frozen for a few
/// seconds. Revealing on that status alone shows a still frame and reads as
/// startup stutter. Requiring real clock progress keeps that dead window behind
/// the loading cover instead.
struct PlaybackStartGate {
    static let requiredAdvance: TimeInterval = 0.5

    private var lastTime: TimeInterval?
    private var advanced: TimeInterval = 0

    mutating func reset() {
        lastTime = nil
        advanced = 0
    }

    /// Returns true once playback has advanced enough to reveal the picture.
    /// `hasStarted` lets an already-revealed player clear its bookkeeping.
    mutating func update(
        currentTime: TimeInterval,
        isPlaying: Bool,
        hasStarted: Bool
    ) -> Bool {
        if hasStarted {
            reset()
            return true
        }
        guard isPlaying, currentTime.isFinite else {
            reset()
            return false
        }
        if let lastTime {
            let delta = currentTime - lastTime
            if delta > 0 {
                advanced += delta
            } else if delta < 0 {
                // A startup seek or engine reload moved the clock backwards.
                advanced = 0
            }
        }
        lastTime = currentTime
        guard advanced >= Self.requiredAdvance else { return false }
        reset()
        return true
    }
}
