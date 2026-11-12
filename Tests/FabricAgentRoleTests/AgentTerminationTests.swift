import AppKit
import FabricAgentRole
import FabricCore
import FabricPlatform
import Testing

/// AppKit's termination requests in the headless role (PN 1.2.4). Both roles share the bundle identifier, so a quit
/// addressed to "Fabric" can reach the agent: only the end of the session stops it, and that without cancelling the end
/// of the session; any other request is passed on to the app while the agent keeps delivering.
@MainActor
struct AgentTerminationTests {
    /// At log out, restart and shut down the agent stops as `SIGTERM` stops it, and its reply waits while the process
    /// ends itself: replying "cancel" would cancel the log out. Nothing is passed on to the app, which hears the end of
    /// the session itself.
    @Test func theEndOfTheSessionStopsTheAgentAndNeverCancelsIt() async {
        // Arrange
        let events = AgentEventFeed()
        let quits = QuitRelayFeed()

        // Act
        let reply = AgentDelegate.reply(to: .sessionEnds, events: events, quits: quits)
        var stops = events.stopRequests.makeAsyncIterator()
        let stop = await stops.next()
        events.send(.diskChanged)
        var heard = events.events.makeAsyncIterator()
        let first = await heard.next()

        // Assert
        #expect(reply == .terminateLater)
        #expect(stop == .applicationTermination)
        #expect(first == .terminate)
    }

    /// A request to quit Fabric that reached the agent (a script's `tell application id … to quit`, the Dock, Activity
    /// Monitor) is passed on to the app, and the agent keeps running: it does not stop (launchd would only start it
    /// again, with a gap in delivery), so the first event its lifecycle hears is the next ordinary one.
    @Test func aRequestToQuitFabricIsPassedOnAndTheAgentKeepsRunning() async {
        // Arrange
        let events = AgentEventFeed()
        let quits = QuitRelayFeed()

        // Act
        let reply = AgentDelegate.reply(to: .quitFabric, events: events, quits: quits)
        var relayed = quits.requests.makeAsyncIterator()
        let passedOn = await relayed.next()
        events.send(.diskChanged)
        var heard = events.events.makeAsyncIterator()
        let first = await heard.next()

        // Assert
        #expect(reply == .terminateCancel)
        #expect(passedOn == .quitFabric)
        #expect(first == .diskChanged)
    }
}
