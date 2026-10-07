import FabricCore
import FabricTestHarness
import Foundation

/// Ownership moving every few seconds between an agent host and an app host that is launched, quit and killed in turn
/// (PN-S3, C3): the agent is relaunched at once when the step kills it, as launchd's `KeepAlive` would.
actor HandoverStorm {
    /// The scenario.
    let scenario: SystemScenario
    /// The agent now running.
    private(set) var agent: SystemHost
    /// The app while one runs.
    private(set) var app: SystemHost?
    /// The steps taken so far.
    private(set) var steps: [StormStep] = []

    /// A storm over a running agent.
    init(scenario: SystemScenario, agent: SystemHost) {
        self.scenario = scenario
        self.agent = agent
    }

    /// The next step of the cycle: launch the app, quit it, launch it, kill it, kill the agent (and relaunch it).
    func step() async throws {
        let next = StormStep.cycle[steps.count % StormStep.cycle.count]
        switch next {
        case .launchApp:
            if app == nil {
                app = try await scenario.launch(.app)
            }
        case .quitApp:
            try await app?.quit()
            app = nil
        case .killApp:
            try await app?.kill()
            app = nil
        case .killAgent:
            try await agent.kill()
            agent = try await scenario.launch(.agent)
        }
        steps.append(next)
    }

    /// Runs a step every `interval` until `duration` passed.
    func run(for duration: Duration, interval: Duration) async throws {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            try await Task.sleep(for: interval)
            try await step()
        }
    }

    /// Ends the storm with the app quit, so the agent owns.
    func settle() async throws {
        try await app?.quit()
        app = nil
    }
}

/// One step of a handover storm.
enum StormStep: Sendable, Equatable {
    /// An app launches; the agent yields to it.
    case launchApp
    /// The running app quits; the agent takes over.
    case quitApp
    /// The running app is killed; the agent takes over.
    case killApp
    /// The agent is killed while it may own, and relaunched.
    case killAgent

    /// The order the storm takes them in.
    static let cycle: [StormStep] = [.launchApp, .quitApp, .launchApp, .killApp, .killAgent, .launchApp, .killAgent, .quitApp]
}
