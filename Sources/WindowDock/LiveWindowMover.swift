import ApplicationServices
import CoreGraphics
import Foundation

final class LiveWindowMover {
    private struct PositionWriter: @unchecked Sendable {
        let write: (AXUIElement, CGPoint) throws -> Void
    }

    private struct Element: @unchecked Sendable {
        let value: AXUIElement
    }

    private struct Request: @unchecked Sendable {
        let windowID: CGWindowID
        let element: Element
        let position: CGPoint
        let generation: UInt64
        let completion: @Sendable (Error?) -> Void
    }

    private final class ApplicationQueue: @unchecked Sendable {
        private static let queuesLock = NSLock()
        private static var queues: [pid_t: DispatchQueue] = [:]
        private let queue: DispatchQueue
        private let lock = NSLock()
        private let group = DispatchGroup()
        private let setPosition: PositionWriter
        private var generation: UInt64
        private var pending: [CGWindowID: Request] = [:]
        private var inFlight: [CGWindowID: [Request]] = [:]
        private var order: [CGWindowID] = []
        private var isRunning = false

        init(
            processID: pid_t,
            generation: UInt64,
            setPosition: PositionWriter
        ) {
            Self.queuesLock.lock()
            if let existing = Self.queues[processID] {
                queue = existing
            } else {
                let newQueue = DispatchQueue(label: "WindowDock.LiveWindowMover.\(processID)")
                Self.queues[processID] = newQueue
                queue = newQueue
            }
            Self.queuesLock.unlock()
            self.generation = generation
            self.setPosition = setPosition
        }

        func submit(_ request: Request) {
            lock.lock()
            guard request.generation == generation else {
                lock.unlock()
                return
            }
            if pending[request.windowID] == nil { order.append(request.windowID) }
            pending[request.windowID] = request
            lock.unlock()
        }

        func startPendingWrites() {
            lock.lock()
            guard !isRunning, !order.isEmpty else {
                lock.unlock()
                return
            }
            isRunning = true
            group.enter()
            queue.async { self.drain() }
            lock.unlock()
        }

        func expectedPositions(for windowIDs: Set<CGWindowID>) -> [CGWindowID: [CGPoint]] {
            lock.lock()
            defer { lock.unlock() }
            var result: [CGWindowID: [CGPoint]] = [:]
            for id in windowIDs {
                result[id] = (inFlight[id] ?? []).map(\.position)
                    + (pending[id].map { [$0.position] } ?? [])
            }
            return result
        }

        func complete(windowID: CGWindowID, position: CGPoint, generation: UInt64) {
            lock.lock()
            inFlight[windowID]?.removeAll {
                $0.generation == generation && $0.position == position
            }
            if inFlight[windowID]?.isEmpty == true { inFlight[windowID] = nil }
            lock.unlock()
        }

        func advanceGeneration(_ generation: UInt64) {
            lock.lock()
            self.generation = generation
            pending.removeAll()
            order.removeAll()
            lock.unlock()
        }

        func waitUntilIdle(until deadline: DispatchTime) -> Bool {
            group.wait(timeout: deadline) == .success
        }

        private func drain() {
            while true {
                lock.lock()
                guard let windowID = order.first,
                      let request = pending.removeValue(forKey: windowID)
                else {
                    order.removeAll()
                    isRunning = false
                    lock.unlock()
                    group.leave()
                    return
                }
                order.removeFirst()
                let shouldSend = request.generation == generation
                if shouldSend { inFlight[windowID, default: []].append(request) }
                lock.unlock()
                guard shouldSend else { continue }
                do {
                    try setPosition.write(request.element.value, request.position)
                    request.completion(nil)
                } catch {
                    request.completion(error)
                }
            }
        }
    }

    private let lock = NSLock()
    private let setPosition: PositionWriter
    private var generation: UInt64 = 0
    private var queues: [pid_t: ApplicationQueue] = [:]

    init(setPosition: @escaping (AXUIElement, CGPoint) throws -> Void = WindowAccess.setPosition) {
        self.setPosition = PositionWriter(write: setPosition)
    }

    func beginGeneration() -> UInt64 {
        lock.lock()
        generation &+= 1
        let current = generation
        let queues = Array(queues.values)
        lock.unlock()
        queues.forEach { $0.advanceGeneration(current) }
        return current
    }

    func advanceGeneration() {
        _ = beginGeneration()
    }

    func startPendingWrites() {
        lock.lock()
        let queues = Array(queues.values)
        lock.unlock()
        queues.forEach { $0.startPendingWrites() }
    }

    func expectedPositions(for windowIDs: [CGWindowID]) -> [CGWindowID: [CGPoint]] {
        lock.lock()
        let queues = Array(queues.values)
        lock.unlock()
        return queues.reduce(into: [:]) { result, queue in
            result.merge(queue.expectedPositions(for: Set(windowIDs))) { existing, new in existing + new }
        }
    }

    func complete(processID: pid_t, windowID: CGWindowID, position: CGPoint, generation: UInt64) {
        lock.lock()
        let queue = queues[processID]
        lock.unlock()
        queue?.complete(windowID: windowID, position: position, generation: generation)
    }

    func submit(
        processID: pid_t,
        windowID: CGWindowID,
        element: AXUIElement,
        position: CGPoint,
        generation requestGeneration: UInt64,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        lock.lock()
        guard requestGeneration == generation else {
            lock.unlock()
            return
        }
        let applicationQueue: ApplicationQueue
        if let existing = queues[processID] {
            applicationQueue = existing
        } else {
            applicationQueue = ApplicationQueue(
                processID: processID, generation: generation, setPosition: setPosition
            )
            queues[processID] = applicationQueue
        }
        lock.unlock()
        applicationQueue.submit(Request(
            windowID: windowID, element: Element(value: element), position: position,
            generation: requestGeneration, completion: completion
        ))
    }

    @discardableResult
    func waitUntilIdle(timeout: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + max(timeout, 0)
        lock.lock()
        let queues = Array(queues.values)
        lock.unlock()
        return queues.allSatisfy { $0.waitUntilIdle(until: deadline) }
    }
}
