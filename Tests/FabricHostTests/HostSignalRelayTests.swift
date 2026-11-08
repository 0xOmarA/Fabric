import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// `--signals relay` (PN 4.4; backbone 2.5): a host writes every signal it posts as a `signal` event and takes the
/// other hosts' signals as `signal` lines, so the harness decides when each reaches a host. A host that ignores yield
/// requests drops a relayed one as it drops a posted one, and a host on the platform channel takes no relayed signal.
@Suite(.scratchDirectory)
struct HostSignalRelayTests {
    /// A posted `storeCommitted` and `accountsChanged` become two `signal` events naming the code and the account (none
    /// for the root's own signal), and a relayed `commandsSubmitted` reaches a subscriber of the host's incoming signals.
    @Test func relayingHostWritesItsPostsAsEventsAndDeliversRelayedSignalsToItsSubscribers() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "relay-signals", ["--host-role", "agent", "--clock", "manual", "--signals", "relay"])
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let signals = host.environment.platformSignals
        var incoming = signals.incoming().makeAsyncIterator()

        // Act
        signals.post(.storeCommitted(account))
        signals.post(.accountsChanged)
        let relayed = signals.relayed(.commandsSubmitted(account))
        let received = await incoming.next()

        // Assert
        let events = host.lines.events(named: "signal").map { [$0[member: "signal"], $0[member: "account"]] }
        #expect(events == [["storeCommitted", .string(account.rawValue)], ["accountsChanged", .null]])
        #expect(relayed == .delivered)
        #expect(received == .commandsSubmitted(account))
    }

    /// A host started with `--ignore-yields true` drops a relayed yield request and delivers every other signal; a host
    /// on the platform channel refuses a relayed signal.
    @Test func relayedYieldRequestIsDroppedByAHostThatIgnoresThemAndPlatformHostsRefuseRelays() async throws {
        // Arrange
        let ignoring = try await ComposedHost.build(
            named: "relay-ignoring", ["--host-role", "agent", "--clock", "manual", "--signals", "relay", "--ignore-yields", "true"])
        let platform = try await ComposedHost.build(named: "relay-platform", ["--host-role", "agent", "--clock", "manual"])
        let account = try AccountKey("0123456789abcdef0123456789abcdef")

        // Act
        let yield = ignoring.environment.platformSignals.relayed(.yieldRequested(account))
        let other = ignoring.environment.platformSignals.relayed(.ownershipReleased(account))
        let refused = platform.environment.platformSignals.relayed(.accountsChanged)

        // Assert
        #expect(yield == .dropped)
        #expect(other == .delivered)
        #expect(refused == .refused)
    }
}
