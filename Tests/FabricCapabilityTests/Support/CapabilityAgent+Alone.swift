import FabricAgentRole
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import Foundation

/// The agent on a Mac whose app has quit (PLAN W15.2; PN 1.2.4, 1.8.7): the app's composed host left the server's
/// timeline when it quit, and with it the count of the agent's exchanges it carried (`CapabilityMac.agentExchanges`),
/// so the agent joins the timeline as a host of its own through the same listener and is settled there, as a test
/// settles the app. Everything the agent does from here (taking Alice's account over, syncing, posting notifications,
/// relaying a click to a fresh app) is the shipping composition's.
///
/// ```swift
/// await app.quit()
/// let alone = try await agent.alone(on: scenario.server)
/// try await alone.settle("the agent's notification") { !alone.posted.isEmpty }
/// ```
@MainActor
final class AgentAlone {
    /// The agent.
    let agent: CapabilityAgent
    /// The server whose timeline settles it.
    let server: CapabilityServer
    /// The agent as a host of the timeline.
    let host: ComposedAppHost

    /// The agent of `agent` joined to `server`'s timeline.
    init(agent: CapabilityAgent, server: CapabilityServer, host: ComposedAppHost) {
        self.agent = agent
        self.server = server
        self.host = host
    }

    /// Settles the agent with the server until `done` holds, letting the agent's own short timers run as
    /// `CapabilityApp.settle` lets the app's; fails at rest.
    func settle(_ what: String, until done: () -> Bool) async throws {
        try await settle(what, untilAsync: { done() })
    }

    /// `settle(_:until:)` for a condition that reads actor state or tuwunel.
    func settle(_ what: String, untilAsync done: () async -> Bool) async throws {
        let time = agent.time
        var passed = Duration.zero
        for _ in 0...CapabilityApp.restDeadlines {
            try await server.timeline.settle()
            if await done() {
                return
            }
            guard let next = time.nextDeadline, passed + next.after <= CapabilityApp.restPatience else {
                throw CapabilityFailure.rested(what, report: "\(time.report)")
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            passed += step
            try await server.timeline.advance(by: step)
        }
        throw CapabilityFailure.rested(what, report: "more than \(CapabilityApp.restDeadlines) deadlines: \(time.report)")
    }

    /// The notifications the agent's presenter added to the Mac's notification centre, oldest first.
    func posted() throws -> [PresenterRequest] {
        guard let presenter = agent.system.presenter as? RecordingPresenter else {
            throw CapabilityFailure.rested("the agent's notifications", report: "the agent's presenter records nothing")
        }
        return try presenter.center.state().adds.filter { $0.presenter == presenter.label }.map(\.request)
    }

    /// Clicks `notification` as the user would, through the response delegate the agent installed (PN 1.8.7): what the
    /// agent's router did with it.
    func click(_ notification: PresenterRequest) async throws -> ResponseOutcome {
        guard let delegate = agent.responseDelegate else {
            throw CapabilityFailure.rested("a click on the agent's notification", report: "the agent installed no response delegate")
        }
        let delivered = DeliveredResponse(
            identifier: notification.identifier, category: .known(notification.category), action: .defaultClick,
            activation: .present(notification.activation.text))
        let clicked: @MainActor () async -> ResponseOutcome = { await delegate.respond(delivered) }
        return await agent.time.activity.root("capability.click", operation: clicked).value
    }

    /// The activation requests the agent's relay wrote to `agent.sqlite` and still keeps, oldest first.
    func activations() async throws -> [ActivationRow] {
        let store = try await AgentStatusStore.open(try agent.system.options.paths(), profile: .host)
        return try await store.activations(after: ActivationSequence(value: 0))
    }
}

extension CapabilityAgent {
    /// Joins the agent to `server`'s timeline as a host of its own, through the server's listener its requests go
    /// through: call it once the app quit (`CapabilityApp.quit`), whose host carried the agent's exchanges until then.
    /// The host leaves the timeline when the agent stops.
    @MainActor
    func alone(on server: CapabilityServer) async throws -> AgentAlone {
        let census = ResourceCensus(activity: time.activity)
        let host = ComposedAppHost(
            name: "agent", root: try system.options.paths().root, time: time, exchanges: census.counter(CensusName("net.inFlight")), frames: HandFrames(),
            beside: { [weak self] in self?.exchanges() ?? 0 })
        joined(host)
        _ = await server.timeline.join(host, through: server.listener)
        return AgentAlone(agent: self, server: server, host: host)
    }
}
