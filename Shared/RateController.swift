import Foundation

/// Adaptive quality: watches how many frames had to be dropped because the network couldn't keep up
/// and scales the encoder's bitrate down fast and back up slowly (AIMD, like TCP).
/// The user's quality setting is the ceiling. Not thread-safe: call from one queue.
struct RateController {
    /// 0.2…1, multiplied with the quality's bitrate.
    private(set) var level: Double = 1
    private var sent = 0
    private var dropped = 0
    private var windowStart: TimeInterval
    private var lastDown: TimeInterval = -.infinity

    static let window: TimeInterval = 1
    static let floor = 0.2
    static let cutFactor = 0.7
    static let raiseStep = 0.1
    /// Wait this long after a cut, with no drops, before raising again.
    static let calm: TimeInterval = 4
    /// Drop share in one window that counts as congestion.
    static let congested = 0.1

    init(now: TimeInterval) { windowStart = now }

    /// Record one encoded-or-dropped frame. Returns the new level when it changed.
    mutating func frame(dropped wasDropped: Bool, now: TimeInterval) -> Double? {
        if wasDropped { dropped += 1 } else { sent += 1 }
        guard now - windowStart >= Self.window - 1e-6 else { return nil }
        let total = sent + dropped
        let share = total > 0 ? Double(dropped) / Double(total) : 0
        sent = 0; dropped = 0; windowStart = now
        let old = level
        if share >= Self.congested {
            level = max(Self.floor, level * Self.cutFactor)
            lastDown = now
        } else if share == 0, now - lastDown >= Self.calm {
            level = min(1, level + Self.raiseStep)
        }
        return level == old ? nil : level
    }

    /// A new stream: forget the counters, and start no lower than half (the network may have recovered).
    mutating func restart(now: TimeInterval) {
        let keep = max(level, 0.5)
        self = RateController(now: now)
        level = keep
    }
}
