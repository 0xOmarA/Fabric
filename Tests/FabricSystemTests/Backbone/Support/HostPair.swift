import FabricCore
import FabricTestHarness
import Foundation

/// An agent host that runs throughout and an app host that comes and goes, for handover storms (EI 4.3 "Handover
/// storms"; C3, C8, C41): commands go to either host's inbox while ownership moves between them.
///
/// `handover()` launches an app when none runs (the agent yields to it) or quits the running one (the agent takes
/// over). A command meant for the app is never sent to one that is quitting: a quit first stops handing the app out and
/// waits until no command is in flight to it.
actor HostPair {
    /// The scenario the hosts belong to.
    let scenario: SystemScenario
    /// The agent, running throughout.
    let agent: SystemHost
    /// The app while one runs and takes commands.
    private var app: SystemHost?
    /// Commands in flight to the app.
    private var appCommands = 0
    /// The handovers so far.
    private(set) var handovers = 0

    /// A pair over a running agent.
    init(scenario: SystemScenario, agent: SystemHost) {
        self.scenario = scenario
        self.agent = agent
    }

    /// The host a command goes to: the app for even `index` while one takes commands, otherwise the agent.
    func target(for index: Int) -> PairTarget {
        if index.isMultiple(of: 2), let app {
            appCommands += 1
            return .app(app)
        }
        return .agent(agent)
    }

    /// Marks a command to `target` answered.
    func finished(_ target: PairTarget) {
        if case .app = target {
            appCommands -= 1
        }
    }

    /// One handover: an app launches, or the running app quits once no command is in flight to it.
    func handover() async throws {
        handovers += 1
        guard let running = app else {
            app = try await scenario.launch(.app)
            return
        }
        app = nil
        while appCommands > 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await running.quit()
    }

    /// The app while one runs.
    var currentApp: SystemHost? {
        app
    }
}

/// The host a storm command went to.
enum PairTarget: Sendable {
    /// The app.
    case app(SystemHost)
    /// The agent.
    case agent(SystemHost)

    /// The host.
    var host: SystemHost {
        switch self {
        case .app(let host), .agent(let host): host
        }
    }
}

/// A send storm: `count` text messages submitted alternately to the app and the agent while ownership moves every
/// `interval`, until every message was submitted.
struct SendStorm: Sendable {
    /// The hosts.
    let pair: HostPair
    /// The account.
    let account: SystemAccount
    /// The room.
    let room: RoomId

    /// Submits `count` messages `<prefix>-<index>`, one per `pace`, with handovers every `interval`; returns the bodies.
    func run(count: Int, prefix: String, interval: Duration, pace: Duration) async throws -> [String] {
        try await run(prefix: prefix, interval: interval, pace: pace) { index, _ in index < count }
    }

    /// Submits messages `<prefix>-<index>`, one per `pace`, with handovers every `interval`, for `duration`; returns the
    /// bodies.
    func run(for duration: Duration, prefix: String, interval: Duration, pace: Duration) async throws -> [String] {
        let end = ContinuousClock.now + duration
        return try await run(prefix: prefix, interval: interval, pace: pace) { _, now in now < end }
    }

    /// Submits messages while `continues(index, now)` holds.
    private func run(
        prefix: String, interval: Duration, pace: Duration, while continues: @escaping @Sendable (Int, ContinuousClock.Instant) -> Bool
    ) async throws -> [String] {
        let pair = pair
        let account = account
        let room = room
        return try await withThrowingTaskGroup(of: [String].self) { group in
            let sending = RunFlag()
            group.addTask {
                while await sending.isRunning {
                    try await Task.sleep(for: interval)
                    if await sending.isRunning {
                        try await pair.handover()
                    }
                }
                return []
            }
            group.addTask {
                var bodies: [String] = []
                var index = 0
                while continues(index, ContinuousClock.now) {
                    let body = "\(prefix)-\(index)"
                    let target = await pair.target(for: index)
                    try await target.host.submitText(body, to: room, account: account.key)
                    await pair.finished(target)
                    bodies.append(body)
                    index += 1
                    if pace > .zero {
                        try await Task.sleep(for: pace)
                    }
                }
                await sending.stop()
                return bodies
            }
            var bodies: [String] = []
            for try await sent in group {
                bodies.append(contentsOf: sent)
            }
            return bodies
        }
    }
}

/// Whether a background activity of a test (a storm's handovers, a peer's sends) still runs.
actor RunFlag {
    /// True until `stop()`.
    private(set) var isRunning = true

    /// A running flag.
    init() {}

    /// Stops the activity.
    func stop() {
        isRunning = false
    }
}
