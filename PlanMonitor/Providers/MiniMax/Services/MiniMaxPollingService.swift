import Foundation

/// Owns the refresh loop: one read of the Token Plan windows per cycle. `OpenCodePollingService`'s
/// shape with a single endpoint: an interruptible sleep, so an interval change applies at once with
/// no fetch; a published deadline for the footer countdown; exponential backoff with jitter while
/// cycles fail transiently.
actor MiniMaxPollingService {
    private let apiClient: MiniMaxAPIClient

    private var pollingTask: Task<Void, Never>?
    private var interval: TimeInterval = 300
    private var inFlight = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var consecutiveFailures = 0
    private var cycleGeneration = 0
    private var onUpdate: (@Sendable (MiniMaxUsage, Date) -> Void)?
    private var onError: (@Sendable (MiniMaxAPIError) -> Void)?
    private var onSchedule: (@Sendable (Date?) -> Void)?
    private var nextFireAt: Date? {
        didSet { onSchedule?(nextFireAt) }
    }

    init(apiClient: MiniMaxAPIClient) {
        self.apiClient = apiClient
    }

    func setCallbacks(
        onUpdate: @escaping @Sendable (MiniMaxUsage, Date) -> Void,
        onError: @escaping @Sendable (MiniMaxAPIError) -> Void,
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
        // Touching the setting means "try again on the new schedule": a pending backoff is
        // dropped rather than scaled, so the countdown restarts at the plain new interval.
        consecutiveFailures = 0
        cycleGeneration &+= 1        // interrupts the pending sleep, no fetch
    }

    /// Restarts the pending cycle from now without fetching.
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

    /// Clears the failure state. Called on disconnect and on a new key.
    func resetSteadyState() {
        consecutiveFailures = 0
    }

    /// The manual Refresh: fetch now, then owe the automatic poll a full delay.
    func refreshNow() async {
        if inFlight {
            // An automatic poll is already reading: its figures are the new ones, so wait for them.
            await untilIdle()
        } else {
            await poll()
        }
        restartCycle()
    }

    // MARK: - Cycle

    private func poll() async {
        guard !inFlight else { return }          // dedupe manual against scheduled
        inFlight = true
        defer { becomeIdle() }

        do {
            let usage = try await apiClient.fetchUsage()
            consecutiveFailures = 0
            onUpdate?(usage, Date())
        } catch {
            let apiError = (error as? MiniMaxAPIError) ?? .network(error.localizedDescription)
            if apiError.isTransient {
                consecutiveFailures += 1
            }
            onError?(apiError)
        }
    }

    /// Returns once no poll is in flight.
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

    /// Exponential backoff with jitter, capped at an hour. The API's rate limit is undocumented.
    private var backoffDelay: TimeInterval? {
        guard consecutiveFailures > 0 else { return nil }
        let exponent = min(consecutiveFailures, 6)
        let base = min(interval * pow(2, Double(exponent)), 3600)
        return base * Double.random(in: 0.85...1.15)
    }
}
