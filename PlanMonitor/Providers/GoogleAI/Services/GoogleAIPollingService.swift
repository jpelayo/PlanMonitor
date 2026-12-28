import Foundation

/// Owns the refresh loop: each cycle runs the helper script once and reads agy's report.
///
/// `OpenCodePollingService`'s shape: an interruptible sleep, so an interval change applies at once
/// with no run; a published deadline for the footer countdown; backoff with jitter while runs fail
/// transiently. A missing script is checked before anything runs, so an uninstalled provider costs
/// one file check per cycle and picks up an installation by itself.
actor GoogleAIPollingService {
    /// agy takes ~3 s; a cold start can take longer (CodexBar allows 90 s).
    static let runTimeout: TimeInterval = 90
    /// A manual Refresh runs the script twice, this far apart (user request, 2026-11-25; 6 s shortened to 4 s the same day — agy measured 2.5–3 s). Script
    /// v2 answers with the report its previous run saved and refreshes it in the background (~3 s
    /// for agy), so the second run is the one that brings the figures of the moment.
    static let collectDelay: TimeInterval = 4

    /// When the second run still brings old figures (agy was slower than `collectDelay`), run again
    /// this far apart, at most `maxRetries` times.
    static let retryDelay: TimeInterval = 2
    static let maxRetries = 3

    private let runner: any GoogleAIScriptRunning
    private let collectDelay: TimeInterval
    private let retryDelay: TimeInterval

    private var pollingTask: Task<Void, Never>?
    private var interval: TimeInterval = 300
    private var inFlight = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var consecutiveFailures = 0
    private var cycleGeneration = 0
    private var onUpdate: (@Sendable (GoogleAIUsage, Date) -> Void)?
    private var onError: (@Sendable (GoogleAIRunError) -> Void)?
    private var onSchedule: (@Sendable (Date?) -> Void)?
    private var nextFireAt: Date? {
        didSet { onSchedule?(nextFireAt) }
    }

    init(
        runner: any GoogleAIScriptRunning,
        collectDelay: TimeInterval = GoogleAIPollingService.collectDelay,
        retryDelay: TimeInterval = GoogleAIPollingService.retryDelay
    ) {
        self.runner = runner
        self.collectDelay = collectDelay
        self.retryDelay = retryDelay
    }

    func setCallbacks(
        onUpdate: @escaping @Sendable (GoogleAIUsage, Date) -> Void,
        onError: @escaping @Sendable (GoogleAIRunError) -> Void,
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
    /// waits for agy itself), run it again `collectDelay` later; and while the script says they are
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
    static func wantsCollect(after result: Result<GoogleAIUsage, GoogleAIRunError>) -> Bool {
        switch result {
        case .success: true
        case .failure(let error): !error.needsSetup && error != .timedOut
        }
    }

    // MARK: - Cycle

    private struct Cycle {
        var result: Result<GoogleAIUsage, GoogleAIRunError>
        /// When the script says these figures were read; `nil` when it does not say.
        var readAt: Date?
        /// Taken before the figures are handed on, so the view model's update time is never earlier.
        var finishedAt: Date

        func isNew(since start: Date) -> Bool { readAt.map { $0 > start } ?? false }
        func isOld(since start: Date) -> Bool { readAt.map { $0 <= start } ?? false }

        func outcome(since start: Date) -> ManualRefreshOutcome {
            if case .failure = result, !GoogleAIPollingService.wantsCollect(after: result) { return .failed }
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

        let result: Result<GoogleAIUsage, GoogleAIRunError>
        var readAt: Date?
        if runner.scriptState() == .notInstalled {
            result = .failure(.scriptMissing)
        } else {
            let run = await runner.run(timeout: Self.runTimeout)
            readAt = run.readAt
            do {
                result = .success(try GoogleAIUsageReport.parse(try run.result.get()))
            } catch {
                result = .failure(error)
            }
        }

        let finishedAt = Date()
        switch result {
        case .success(let usage):
            consecutiveFailures = 0
            onUpdate?(usage, finishedAt)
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
