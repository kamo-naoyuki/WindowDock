import CoreGraphics
import Foundation

/// Keeps the newest sampled frame and applies it no more often than the display refresh interval.
public struct ManagedWindowFollowThrottle {
    private let minimumInterval: TimeInterval
    private var lastAppliedAt: TimeInterval?
    private var pendingFrame: CGRect?

    public init(framesPerSecond: Int) {
        minimumInterval = 1 / TimeInterval(max(framesPerSecond, 1))
    }

    public mutating func submit(_ frame: CGRect, at time: TimeInterval) -> CGRect? {
        pendingFrame = frame
        return takePending(at: time)
    }

    public mutating func flush(at time: TimeInterval) -> CGRect? {
        takePending(at: time)
    }

    public mutating func reset() {
        lastAppliedAt = nil
        pendingFrame = nil
    }

    public func timeUntilNextFrame(at time: TimeInterval) -> TimeInterval? {
        guard let lastAppliedAt, pendingFrame != nil else { return nil }
        return max(0, minimumInterval - (time - lastAppliedAt))
    }

    private mutating func takePending(at time: TimeInterval) -> CGRect? {
        if let lastAppliedAt, time - lastAppliedAt < minimumInterval { return nil }
        guard let frame = pendingFrame else { return nil }
        pendingFrame = nil
        lastAppliedAt = time
        return frame
    }
}
