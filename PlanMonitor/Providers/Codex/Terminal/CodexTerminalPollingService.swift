import Foundation

/// Owns the terminal route's refresh loop: each cycle runs the helper script once and reads codex's
/// reply. `GoogleAIPollingService`, copied: an interruptible sleep, a published deadline, backoff
/// with jitter while runs fail transiently, and a missing script checked before anything runs.
actor CodexTerminalPollingService {
    /// codex app-server answers in about a second; a cold start can take longer.
    static let runTimeout: TimeInterval = 60
    /// A manual Refresh runs the script twice, this far apart: the first run answers with the
    /// previous run's reply and refreshes it in the background, the second brings the figures of
    /// the moment.
    static let collectDelay: TimeInterval = 4

    /// When the second run still brings old figures (codex was slower than `collectDelay`), run again
    /// this far apart, at most `maxRetries` times.
    static let retryDelay: TimeInterval = 2
    static let maxRetries = 3

    private let runner: any CodexTerminalRunning
    private let collectDelay: TimeInterval
    private let retryDelay: TimeInterval

    private var pollingTask: Task<Void, Never>?
    private var interval: TimeInterval = 300
    private var inFlight = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var consecutiveFailures = 0
    private var cycleGeneration = 0
    private var onUpdate: (@Sendable (CodexUsageData) -> Void)?
    private var onError: (@Sendable (CodexTerminalError) -> Void)?
    private var onSchedule: (@Sendable (Date?) -> Void)?
    private var nextFireAt: Date? {
        didSet { onSchedule?(nextFireAt) }
    }

    init(
        runner: any CodexTerminalRunning,
        collectDelay: TimeInterval = CodexTerminalPollingService.collectDelay,
        retryDelay: TimeInterval = CodexTerminalPollingService.retryDelay
    ) {
        self.runner = runner
        self.collectDelay = collectDelay
        self.retryDelay = retryDelay
    }

    var isRunning: Bool { pollingTask != nil }

    func setCallbacks(
        onUpdate: @escaping @Sendable (CodexUsageData) -> Void,
        onError: @escaping @Sendable (CodexTerminalError) -> Void,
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
                await self.scheduledPoll()
                await self.sleepUntilNextCycle()
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        nextFireAt = nil
    }

    /// The manual Refresh. The script answers with its previous run's figures and reads new ones in
    /// the background, so: run it; unless those figures are already new (after 30 idle minutes it
    /// waits for codex itself), run it again `collectDelay` later; and while the script says they are
    /// still old, a few times more. Then owe the automatic poll a full delay. Waits for a poll
    /// already running instead of giving up. A setup state or a timeout gets no second run —
    /// nothing new is coming. A script too old to say when it read its figures gets just the two runs.
    @discardableResult
    func refreshNow() async -> ManualRefreshOutcome {
        await untilIdle()
        let start = Date()
        var cycle = await poll()
        if Self.wantsCollect(after: cycle.result), !cycle.isNew(since: start) {
            await pause(collectDelay)
            cycle = await poll()
            var retries = 0
            while cycle.isOld(since: start), Self.wantsCollect(after: cycle.result), retries < Self.maxRetries {
                await pause(retryDelay)
                cycle = await poll()
                retries += 1
            }
        }
        restartCycle()
        return cycle.outcome(since: start)
    }

    private func pause(_ delay: TimeInterval) async {
        guard delay > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }

    /// A setup state or a timeout gets no second run — nothing new is coming.
    static func wantsCollect(after result: Result<CodexUsageData, CodexTerminalError>) -> Bool {
        switch result {
        case .success: true
        case .failure(let error): !error.needsSetup && error != .timedOut
        }
    }

    // MARK: - Cycle

    private struct Cycle {
        var result: Result<CodexUsageData, CodexTerminalError>
        /// When the script says these figures were read; `nil` when it does not say.
        var readAt: Date?
        /// Taken before the figures are handed on, so the view model's update time is never earlier.
        var finishedAt: Date

        func isNew(since start: Date) -> Bool { readAt.map { $0 > start } ?? false }
        func isOld(since start: Date) -> Bool { readAt.map { $0 <= start } ?? false }

        func outcome(since start: Date) -> ManualRefreshOutcome {
            if case .failure = result, !CodexTerminalPollingService.wantsCollect(after: result) { return .failed }
            if isOld(since: start) { return .old }
            if case .success = result { return .new(from: finishedAt) }
            return .failed
        }
    }

    /// The automatic poll: skipped while a manual Refresh is running the script.
    private func scheduledPoll() async {
        guard !inFlight else { return }
        await poll()
    }

    /// One run of the script, after any run already in flight.
    @discardableResult
    private func poll() async -> Cycle {
        while inFlight {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
        inFlight = true
        defer { becomeIdle() }

        let result: Result<CodexUsageData, CodexTerminalError>
        var readAt: Date?
        if runner.scriptState() == .notInstalled {
            result = .failure(.scriptMissing)
        } else {
            let run = await runner.run(timeout: Self.runTimeout)
            readAt = run.readAt
            do {
                result = .success(try CodexTerminalReport.parse(try run.result.get()))
            } catch {
                result = .failure(error)
            }
        }

        let finishedAt = Date()
        switch result {
        case .success(let usage):
            consecutiveFailures = 0
            onUpdate?(usage)
        case .failure(let error):
            if error.isTransient {
                consecutiveFailures += 1
            }
            onError?(error)
        }
        return Cycle(result: result, readAt: readAt, finishedAt: finishedAt)
    }

    /// Returns once no run is in flight.
    private func untilIdle() async {
        while inFlight {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    private func becomeIdle() {
        inFlight = false
        let waiting = idleWaiters
        idleWaiters = []
        waiting.forEach { $0.resume() }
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
