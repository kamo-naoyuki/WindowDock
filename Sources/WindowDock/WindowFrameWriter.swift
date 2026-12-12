import ApplicationServices
import Foundation

/// One serial queue per application for the Accessibility writes made off the main thread, so writes to an app never
/// overlap and an app that is slow to answer holds up only its own windows.
enum ApplicationAccessQueues {
    private static let lock = NSLock()
    private static var queues: [pid_t: DispatchQueue] = [:]

    static func queue(for processID: pid_t) -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        if let queue = queues[processID] { return queue }
        let queue = DispatchQueue(label: "WindowDock.ApplicationAccess.\(processID)")
        queues[processID] = queue
        return queue
    }
}

/// Sets window frames off the main thread, so WindowDock never waits for an app that is slow to answer or doesn't
/// answer. Each app's windows are written in the order they were first submitted; a window's latest frame replaces
/// one not yet written.
final class WindowFrameWriter: @unchecked Sendable {
    enum Outcome: Sendable {
        case applied
        /// The window is in native full screen, where it keeps its frame.
        case fullScreen
        case failed(Error)
    }

    struct Operations: @unchecked Sendable {
        var frame: (AXUIElement) throws -> CGRect
        var setFrame: (AXUIElement, CGRect) throws -> Void
        var setPosition: (AXUIElement, CGPoint) throws -> Void
        var isFullScreen: (AXUIElement) -> Bool
    }

    /// Called on the writing queue with the outcome and how long the app took to answer.
    typealias Completion = @Sendable (Outcome, TimeInterval) -> Void

    private struct Job: @unchecked Sendable {
        let element: AXUIElement
        let frame: CGRect
        let completion: Completion
    }

    private final class Application {
        var pending: [UUID: Job] = [:]
        var order: [UUID] = []
        var writing: UUID?
        var isRunning = false
    }

    private let operations: Operations
    private let condition = NSCondition()
    private var applications: [pid_t: Application] = [:]

    init(operations: Operations) {
        self.operations = operations
    }

    convenience init(access: WindowAccessClient) {
        self.init(operations: Operations(
            frame: access.frame, setFrame: access.setFrame, setPosition: access.setPosition,
            isFullScreen: access.isFullScreen
        ))
    }

    func submit(
        _ frame: CGRect, for id: UUID, element: AXUIElement, processID: pid_t,
        completion: @escaping Completion
    ) {
        condition.lock()
        let application = applications[processID] ?? Application()
        applications[processID] = application
        if application.pending[id] == nil { application.order.append(id) }
        application.pending[id] = Job(element: element, frame: frame, completion: completion)
        let starts = !application.isRunning
        application.isRunning = true
        condition.unlock()
        if starts { ApplicationAccessQueues.queue(for: processID).async { self.drain(processID) } }
    }

    /// Drops the frames not yet written, returning them by window. A frame being written still completes.
    @discardableResult
    func cancelPending(for ids: Set<UUID>? = nil) -> [UUID: CGRect] {
        condition.lock()
        defer { condition.unlock() }
        var dropped: [UUID: CGRect] = [:]
        for application in applications.values {
            for (id, job) in application.pending where ids?.contains(id) ?? true {
                dropped[id] = job.frame
                application.pending.removeValue(forKey: id)
            }
            application.order.removeAll { application.pending[$0] == nil }
        }
        return dropped
    }

    /// The apps whose windows are being written or waiting to be.
    var busyProcessIDs: Set<pid_t> {
        condition.lock()
        defer { condition.unlock() }
        return Set(applications.filter(\.value.isRunning).keys)
    }

    /// Waits until the frames of `ids`, or of every window, are written. Returns false if that took too long.
    @discardableResult
    func waitUntilIdle(for ids: Set<UUID>? = nil, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(max(timeout, 0))
        condition.lock()
        defer { condition.unlock() }
        while isBusy(with: ids) {
            guard condition.wait(until: deadline) else { return !isBusy(with: ids) }
        }
        return true
    }

    private func isBusy(with ids: Set<UUID>?) -> Bool {
        guard let ids else { return applications.values.contains(where: \.isRunning) }
        return applications.values.contains { application in
            application.writing.map(ids.contains) == true || application.pending.keys.contains(where: ids.contains)
        }
    }

    private func drain(_ processID: pid_t) {
        while true {
            condition.lock()
            guard let application = applications[processID] else {
                condition.unlock()
                return
            }
            application.writing = nil
            guard let id = application.order.first else {
                application.isRunning = false
                condition.broadcast()
                condition.unlock()
                return
            }
            application.order.removeFirst()
            guard let job = application.pending.removeValue(forKey: id) else {
                condition.unlock()
                continue
            }
            application.writing = id
            condition.broadcast()
            condition.unlock()
            let start = ProcessInfo.processInfo.systemUptime
            let outcome = write(job)
            job.completion(outcome, ProcessInfo.processInfo.systemUptime - start)
        }
    }

    private func write(_ job: Job) -> Outcome {
        guard !operations.isFullScreen(job.element) else { return .fullScreen }
        do {
            let actual = try operations.frame(job.element)
            if actual.size != job.frame.size {
                try operations.setFrame(job.element, job.frame)
            } else if actual.origin != job.frame.origin {
                try operations.setPosition(job.element, job.frame.origin)
            }
            return .applied
        } catch {
            return .failed(error)
        }
    }
}
