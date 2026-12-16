import Foundation

/// Keyframes shared by the panda's position and its drawings. Each step lifts the opposite foot.
public struct TabPandaWalk {
    public enum Pose: Hashable {
        case sleeping(phase: CGFloat)
        case startled(lift: CGFloat, gaze: CGFloat)
        case jumping
        case rising(CGFloat)
        case walking(phase: CGFloat, left: Bool)

        public static let asleep = Pose.sleeping(phase: 0)
    }

    public struct Frame {
        public let position: CGPoint
        public let pose: Pose
    }

    public let frames: [Frame]
    public var duration: TimeInterval { Double(frames.count - 1) / 16 }

    public init(from start: CGPoint, to end: CGPoint, continuing: Bool = false) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let steps = min(12, max(2, Int((hypot(dx, dy) / 32).rounded())))
        let rise: [Pose] = [.asleep, .rising(0), .rising(0.12), .rising(0.36), .rising(0.68), .rising(0.92)]
        var frames = continuing ? [] : rise.map { Frame(position: start, pose: $0) }
        for tick in 0 ..< steps * 6 {
            let phase = CGFloat(tick % 12) * .pi / 6
            // Linger on each planted foot, then shift the weight onto the other one.
            let progress = (CGFloat(tick) / 6 - sin(2 * phase) / (4 * .pi)) / CGFloat(steps)
            let position = CGPoint(x: start.x + dx * progress, y: start.y + dy * progress)
            frames.append(Frame(position: position, pose: .walking(phase: phase, left: dx < 0)))
        }
        frames.append(Frame(position: end, pose: .rising(1)))
        frames += rise.reversed().map { Frame(position: end, pose: $0) }
        self.frames = frames
    }
}
