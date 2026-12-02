public struct LiveFollowCoverageRefreshThrottle {
    private var scheduledGeneration: UInt64?

    public init() {}

    public mutating func schedule(for generation: UInt64) -> Bool {
        guard scheduledGeneration != generation else { return false }
        scheduledGeneration = generation
        return true
    }

    @discardableResult
    public mutating func finish(for generation: UInt64) -> Bool {
        guard scheduledGeneration == generation else { return false }
        scheduledGeneration = nil
        return true
    }
}
