import Foundation

/// Owns the refresh loop: each cycle runs the helper script once and reads bl's reply.
/// `GoogleAIPollingService`, copied: an interruptible sleep, a published deadline, backoff with
/// jitter while runs fail transiently, and a missing script checked before anything runs.
actor AlibabaPollingService {
    /// bl measured 1.4–2 s on 2026-12-09; a cold Node start can take longer.
    static let runTimeout: TimeInterval = 60
    /// A manual Refresh runs the script twice, this far apart: the first run answers with the
    /// previous run's reply and refreshes it in the background (~2 s for bl), the second brings the
    /// figures of the moment.
    static let collectDelay: TimeInterval = 3

    private let runner: any AlibabaScriptRunning
    private let collectDelay: TimeInterval

    private var pollingTask: Task<Void, Never>?
    private var interval: TimeInterval = 300
    private var inFlight = false
    private var consecutiveFailures = 0
    private var cycleGeneration = 0
    private var onUpdate: (@Sendable (AlibabaUsage, Date) -> Void)?
    private var onError: (@Sendable (AlibabaRunError) -> Void)?
    private var onSchedule: (@Sendable (Date?) -> Void)?
    private var nextFireAt: Date? {
        didSet { onSchedule?(nextFireAt) }
    }

    init(runner: any AlibabaScriptRunning, collectDelay: TimeInterval = AlibabaPollingService.collectDelay) {
        self.runner = runner
        self.collectDelay = collectDelay
    }

    func setCallbacks(
        onUpdate: @escaping @Sendable (AlibabaUsage, Date) -> Void,
        onError: @escaping @Sendable (AlibabaRunError) -> Void,
        onSchedule: (@Sendable (Date?) -> Void)? = nil
    ) {
        self.onUpdate = onUpdate
        self.onError = onError
        self.onSchedule = onSchedule
    }

    func setInterval(_ newValue: TimeInterval) {
        let clamped = max(180, newValue)
        guard clamped != interval else { return }
        interval = clamped
        consecutiveFailures = 0
        cycleGeneration &+= 1        // interrupts the pending sleep, no run
    }

    /// Restarts the pending cycle from now without running.
    func restartCycle() {
        cycleGeneration &+= 1
    }

    func start() {
        stop()
        pollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.poll()
                await self.sleepUntilNextCycle()
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        nextFireAt = nil
    }

    /// The manual Refresh: run now; when the script did run, run it again `collectDelay` later to
    /// pick up what its background bl just read; then owe the automatic poll a full delay.
    func refreshNow() async {
        if let first = await poll(), Self.wantsCollect(after: first) {
            if collectDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(collectDelay * 1_000_000_000))
            }
            await poll()
        }
        restartCycle()
    }

    /// A setup state or a timeout gets no second run — nothing new is coming.
    static func wantsCollect(after result: Result<AlibabaUsage, AlibabaRunError>) -> Bool {
        switch result {
        case .success: true
        case .failure(let error): !error.needsSetup && error != .timedOut
        }
    }

    // MARK: - Cycle

    /// What the run gave, or `nil` when another run was already in flight.
    @discardableResult
    private func poll() async -> Result<AlibabaUsage, AlibabaRunError>? {
        guard !inFlight else { return nil }
        inFlight = true
        defer { inFlight = false }

        let result: Result<AlibabaUsage, AlibabaRunError>
        if runner.scriptState() == .notInstalled {
            result = .failure(.scriptMissing)
        } else {
            do {
                let data = try await runner.run(timeout: Self.runTimeout)
                result = .success(try AlibabaUsageReport.parse(data))
            } catch {
                result = .failure(error)
            }
        }

        switch result {
        case .success(let usage):
            consecutiveFailures = 0
            onUpdate?(usage, Date())
        case .failure(let error):
            if error.isTransient {
                consecutiveFailures += 1
            }
            onError?(error)
        }
        return result
    }

    // MARK: - Interruptible sleep

    private func sleepUntilNextCycle() async {
        var generation = cycleGeneration
        var deadline = nextDeadline()
        nextFireAt = deadline
        defer { nextFireAt = nil }
        while !Task.isCancelled {
            if cycleGeneration != generation {
                generation = cycleGeneration
                deadline = nextDeadline()
                nextFireAt = deadline
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return }
            let slice = min(remaining, 1.0)
            try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
        }
    }

    private func nextDeadline(from now: Date = Date()) -> Date {
        now.addingTimeInterval(backoffDelay ?? interval)
    }

    private var backoffDelay: TimeInterval? {
        guard consecutiveFailures > 0 else { return nil }
        let exponent = min(consecutiveFailures, 6)
        let base = min(interval * pow(2, Double(exponent)), 3600)
        return base * Double.random(in: 0.85...1.15)
    }
}
