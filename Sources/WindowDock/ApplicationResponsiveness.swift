import AppKit

/// Keeps WindowDock's main thread from waiting again and again for an app that doesn't answer Accessibility requests,
/// e.g. one that hangs or was swapped out. After one request times out, the app is not asked on the main thread until a
/// check in the background finds that it answers.
@MainActor
final class ApplicationResponsiveness {
    private struct Check: @unchecked Sendable {
        let element: AXUIElement
        let probe: (AXUIElement) -> WindowProbeResult
    }

    /// A request that fails after this long is taken as timed out; requests give up after 0.3 seconds.
    private static let timeoutInterval: TimeInterval = 0.2
    private static let checkInterval: TimeInterval = 2

    private let probe: (AXUIElement) -> WindowProbeResult
    /// The element to check for each app that doesn't answer.
    private var unanswered: [pid_t: AXUIElement] = [:]
    private var checking: Set<pid_t> = []
    private var timer: Timer?

    init(probe: @escaping (AXUIElement) -> WindowProbeResult) {
        self.probe = probe
    }

    deinit { timer?.invalidate() }

    func isAnswering(_ candidate: WindowCandidate) -> Bool {
        unanswered[candidate.application.processIdentifier] == nil
    }

    /// Makes a request that returns nil when it fails, or returns nil without making it while the app doesn't answer.
    func ask<Value>(_ candidate: WindowCandidate, _ request: () -> Value?) -> Value? {
        ask(candidate.application, checking: candidate.element, request)
    }

    /// `element` is the app's element that is checked in the background if the request times out.
    func ask<Value>(
        _ application: NSRunningApplication, checking element: AXUIElement, _ request: () -> Value?
    ) -> Value? {
        let processID = application.processIdentifier
        guard unanswered[processID] == nil else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        if let value = request() { return value }
        if ProcessInfo.processInfo.systemUptime - start >= Self.timeoutInterval {
            unanswered[processID] = element
            WindowAccess.logger
                .notice("PID \(processID, privacy: .public) did not answer; checking in the background")
            startChecking()
        }
        return nil
    }

    private func startChecking() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.checkApplications()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkApplications() {
        for (processID, element) in unanswered where checking.insert(processID).inserted {
            let check = Check(element: element, probe: probe)
            // Not the app's frame-writing queue, which the main thread can wait for.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                // Any other result, e.g. for a window that closed or an app that quit, is an answer.
                let answered = check.probe(check.element).error != .cannotComplete
                // Unlike the main queue, this is also delivered inside a nested run loop, e.g. of an alert.
                let mainLoop = CFRunLoopGetMain()
                CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) {
                    MainActor.assumeIsolated { self?.finishCheck(of: processID, answered: answered) }
                }
                CFRunLoopWakeUp(mainLoop)
            }
        }
    }

    private func finishCheck(of processID: pid_t, answered: Bool) {
        checking.remove(processID)
        guard answered, unanswered.removeValue(forKey: processID) != nil else { return }
        WindowAccess.logger.notice("App \(processID, privacy: .public) answers again")
        guard unanswered.isEmpty else { return }
        timer?.invalidate()
        timer = nil
    }
}
