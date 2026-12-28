import Foundation

/// What the MCP `refresh` tool answers: ids only, never figures. Always the same four keys.
nonisolated struct ServiceRefreshReply: Sendable, Equatable {
    struct Failure: Sendable, Equatable {
        var id: String
        /// A fixed code, never a displayed message.
        var code: String
    }

    /// New figures arrived, read after the call.
    var done: [String] = []
    /// Not here yet; the refresh carries on in the background.
    var pending: [String] = []
    /// Finished with no new figures.
    var failed: [Failure] = []
    /// Refreshed by this tool less than a minute ago: nothing was started.
    var recent: [String] = []

    var json: ServiceJSON {
        .object([
            ("done", .array(done.map(ServiceJSON.string))),
            ("pending", .array(pending.map(ServiceJSON.string))),
            ("failed", .object(failed.map { ServiceJSON.Member(key: $0.id, value: .string($0.code)) })),
            ("recent", .array(recent.map(ServiceJSON.string))),
        ])
    }
}

/// Refreshes every enabled provider (`nil`), or the one served under an id.
typealias ServiceRefreshAction = @concurrent @Sendable (String?) async -> ServiceRefreshReply

/// The only thing in the Service that starts a fetch, and only for the MCP `refresh` tool. It presses
/// the same Refresh as the dropdown (`ProviderRuntimeCoordinator.refresh`), one task per provider,
/// and answers before the listener's 10-second limit: what is not in by then is `pending` and carries
/// on. Callers at the same time share one refresh.
@MainActor
final class ServiceRefresher {
    private enum Verdict: Equatable {
        case done
        case pending
        case failed(String)
    }

    /// One provider's refresh in progress, shared by everyone waiting for it.
    private final class Run {
        var verdict: Verdict?
    }

    private struct Finished {
        var at: ContinuousClock.Instant
        var verdict: Verdict
        /// Someone has been told the result. One that ended after its caller was told `pending` is
        /// handed to the next caller, not hidden behind `recent`.
        var delivered = false
    }

    private let coordinator: ProviderRuntimeCoordinator
    private let dataset: () -> ServiceDataset
    private let maximumWait: Duration
    private let quietPeriod: Duration
    private let settleTime: Duration
    private let clock = ContinuousClock()

    private var running: [ProviderID: Run] = [:]
    private var finished: [ProviderID: Finished] = [:]

    init(
        coordinator: ProviderRuntimeCoordinator,
        maximumWait: Duration = .seconds(8),
        quietPeriod: Duration = .seconds(60),
        settleTime: Duration = .seconds(1),
        dataset: @escaping () -> ServiceDataset
    ) {
        self.coordinator = coordinator
        self.maximumWait = maximumWait
        self.quietPeriod = quietPeriod
        self.settleTime = settleTime
        self.dataset = dataset
    }

    /// What the listener calls: hops to the main actor and back.
    var action: ServiceRefreshAction {
        { [self] id in await self.refresh(id) }
    }

    /// Refreshes `serviceID`'s provider, or every enabled one, and waits at most `maximumWait`.
    func refresh(_ serviceID: String?) async -> ServiceRefreshReply {
        let enabled = Set(dataset().reports.map(\.id))
        let targets = ProviderID.allCases.filter { provider in
            guard provider.serviceIDs.contains(where: enabled.contains) else { return false }
            return serviceID.map(provider.serviceIDs.contains) ?? true
        }

        var waiting: [ProviderID: Run] = [:]
        var settled: [ProviderID: Verdict] = [:]
        var recent: Set<ProviderID> = []
        for provider in targets {
            if let run = running[provider] {
                waiting[provider] = run
            } else if let last = finished[provider], last.at.duration(to: clock.now) < quietPeriod {
                if last.delivered {
                    recent.insert(provider)
                } else {
                    settled[provider] = last.verdict
                    finished[provider]?.delivered = true
                }
            } else {
                waiting[provider] = start(provider)
            }
        }

        let deadline = clock.now + maximumWait
        while waiting.values.contains(where: { $0.verdict == nil }), clock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }

        var reply = ServiceRefreshReply()
        for provider in targets {
            if recent.contains(provider) {
                reply.recent += provider.serviceIDs
                continue
            }
            if waiting[provider]?.verdict != nil { finished[provider]?.delivered = true }
            switch settled[provider] ?? waiting[provider]?.verdict ?? .pending {
            case .done: reply.done += provider.serviceIDs
            case .pending: reply.pending += provider.serviceIDs
            case .failed(let code): reply.failed += provider.serviceIDs.map { .init(id: $0, code: code) }
            }
        }
        return reply
    }

    // MARK: - One provider

    /// Its own task, never cancelled when the answer goes out.
    private func start(_ provider: ProviderID) -> Run {
        let run = Run()
        running[provider] = run
        Task {
            let verdict = await perform(provider)
            run.verdict = verdict
            running[provider] = nil
            // A pending one may be asked again at once.
            finished[provider] = verdict == .pending ? nil : Finished(at: clock.now, verdict: verdict)
        }
        return run
    }

    private func perform(_ provider: ProviderID) async -> Verdict {
        let start = Date()
        if coordinator.isDemo(provider) { return .failed("demo") }
        if coordinator.isRefreshing(provider) {
            // The user pressed Refresh a moment ago: theirs will do, if it brings new figures.
            await untilNotRefreshing(provider)
            if await settle(provider, since: start) == .done { return .done }
            await untilNotRefreshing(provider)
        }
        await coordinator.refresh(provider)
        return await settle(provider, since: start)
    }

    private func untilNotRefreshing(_ provider: ProviderID) async {
        while coordinator.isRefreshing(provider) {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Figures reach the view model a moment after the fetch returns, so anything but `done` gets
    /// `settleTime` to become it.
    private func settle(_ provider: ProviderID, since start: Date) async -> Verdict {
        let deadline = clock.now + settleTime
        while true {
            let verdict = judge(provider, since: start)
            if verdict == .done || clock.now >= deadline { return verdict }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func judge(_ provider: ProviderID, since start: Date) -> Verdict {
        guard let report = dataset().reports.first(where: { provider.serviceIDs.contains($0.id) }) else {
            return .failed(ServiceRouter.LookupError.disabled.rawValue)
        }
        var newFrom = start
        switch coordinator.refreshOutcome(provider) {
        case .old: return .pending
        case .failed: return .failed(Self.code(report))
        // The first of a script's two runs also moves `updated`, with old figures: only the last
        // run's count.
        case .new(let from): newFrom = max(start, from)
        case nil: break
        }
        guard report.state == .connected, report.error == nil, let updated = report.updated, updated >= newFrom else {
            return .failed(Self.code(report))
        }
        return .done
    }

    /// The Service's own vocabulary: the report's error, else its state, else that nothing came.
    private static func code(_ report: ServiceProviderReport) -> String {
        if let error = report.error { return error }
        return report.state == .connected ? "noAnswer" : report.state.rawValue
    }
}
