import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Settings stops waiting for Set Up Recovery (a key Fabric makes), Change Recovery Key and Reset Identity after their
/// deadline of 120 seconds while the operation goes on in the background (the third audit's fourth grade A finding).
/// Before, a key that arrived after the deadline was dropped: recovery was set up with a key nobody saw. Now the store
/// keeps it sealed until the person confirms they saved it; the Recovery row says a recovery key is waiting to be saved,
/// the reminder goes on, and Show Recovery Key… shows the very key the server's secret storage opens with.
///
/// The server holds the new default key, its answer held at the proxy, while the app's clock is moved: the answer is let
/// through just before the deadline, at it, and long after it, for each of the three actions. A held request times out
/// on the app's clock and the operation would read the default back and go on, so once the write reached the server
/// every account-data request waits too, and the operation ends only when the test lets them through.
///
/// While they wait, each held request times out after 30 seconds and is sent again after the retry's pause, so "just
/// before" means an answer the app still waits for: the case checks that one held request is still awaited when it
/// lets them through. The pauses are exact (the test composition fixes every retry's jitter); with a random pause the
/// release could fall between a timed-out attempt and a resend due after the deadline, and the action then rightly
/// timed out (the order of 2026-11-17's single failure).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryKeyDeadlineCapabilityTests {
    /// When the held answer is let through, against the action's deadline.
    enum Arrival: String, CaseIterable, Sendable {
        /// A second before the deadline: the strip shows the key, and the person leaves it without confirming.
        case justBefore
        /// When the deadline passes: the strip has just said it stopped waiting.
        case atTheDeadline
        /// Ten minutes after the deadline.
        case longAfter
    }

    /// The three actions that make a recovery key Settings shows once.
    enum MadeKey: String, CaseIterable, Sendable {
        /// Set Up Recovery with a key Fabric makes.
        case setUp
        /// Change Recovery Key to a key Fabric makes.
        case change
        /// Reset Identity, which makes a new recovery key too.
        case reset

        /// The action.
        var action: SecurityAction {
            switch self {
            case .setUp: .setUpRecovery(.randomKey)
            case .change: .changeRecoveryKey(.randomKey)
            case .reset: .resetIdentity
            }
        }
    }

    /// Every account-data request of the account.
    static let accountData = ProxyMatch(path: "/account_data/")

    /// Each action, its answer let through at each point around the deadline: the key it made is kept and offered until
    /// it is confirmed, and it opens the server's secret storage.
    @Test(arguments: MadeKey.allCases, Arrival.allCases)
    func aKeyMadeAroundTheDeadlineIsKeptUntilConfirmed(made: MadeKey, arrival: Arrival) async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            if made == .change {
                let first = try await app.perform(.setUpRecovery(.randomKey))
                guard case .completed(.recoveryKeyCreated(let key?)) = first else {
                    Issue.record("setting up recovery first ended \(first)")
                    return
                }
                _ = try await app.perform(.confirmRecoveryKeySaved(key))
            }
            let actions = try app.session.settings.securityActions
            let mark = try await app.listener.logMark()
            let write = try await app.listener.addRule(RecoveryKeyLaterCapabilityTests.defaultKeyWrite, .hold(name: "default", until: .release))

            // Act
            await app.act { actions.begin(made.action) }
            if case .confirming = actions.state {
                await app.act { actions.confirm() }
            }
            if made == .reset {
                try await app.answerPasswordStage(with: alice.password)
            }
            try await RecoveryKeyLaterCapabilityTests.settleWritten(app, since: mark)
            let rest = try await app.listener.addRule(Self.accountData, .hold(name: "default", until: .release))
            let deadline = made.action.deadline
            switch arrival {
            case .justBefore:
                try await app.server.timeline.advance(by: deadline - .seconds(1))
            case .atTheDeadline:
                try await app.server.timeline.advance(by: deadline)
            case .longAfter:
                try await app.server.timeline.advance(by: deadline)
                try await app.server.timeline.settle()
                try await app.server.timeline.advance(by: .seconds(600))
            }
            try await app.server.timeline.settle()
            let whenReleased = actions.state
            let pending = try await app.listener.pending()
            let awaited = pending.parked - pending.abandoned
            try await app.listener.removeRule(rest)
            try await app.listener.removeRule(write)
            _ = try await app.listener.release(name: "default")
            try await app.settle("the action ended") { if case .finished = actions.state { true } else { false } }
            let ended = actions.state
            await app.act { actions.dismiss() }
            let (kept, opens) = try await RecoveryKeyLaterCapabilityTests.keptKeyOpensStorage(app, alice, scenario)
            let row = EncryptionRows.recovery(try app.securityOverview())

            // Assert
            switch arrival {
            case .justBefore:
                #expect(awaited >= 1, "no held request was still awaited when the answer was let through: \(pending)")
                #expect(whenReleased == .running(made.action), "\(whenReleased)")
                if case .finished(_, .completed(.recoveryKeyCreated(let shown?))) = ended {
                    #expect(kept == shown.revealForRecovery(), "the key kept is the key the strip showed")
                } else {
                    Issue.record("\(made) ended \(ended)")
                }
            case .atTheDeadline, .longAfter:
                #expect(whenReleased == .finished(made.action, .timedOut), "\(whenReleased)")
            }
            #expect(kept != nil, "\(made) ended \(ended)")
            #expect(opens == true)
            #expect(row.line == PrivacyCopy.recoveryKeyNotSaved)
            #expect(row.button == .action(PrivacyCopy.showRecoveryKey, .showKeptRecoveryKey))
            #expect(app.footBanner?.content.fix == .showRecoveryKey)
        }
    }
}
