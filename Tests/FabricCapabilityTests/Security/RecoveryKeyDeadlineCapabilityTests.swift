import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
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
/// "Just before" needs a response the app still awaits. After the held write times out at 30 seconds, the proxy
/// rate-limits the first read-back for 75 seconds so the next read is still live one second before the sheet deadline.
/// A parked sync does not count as a held response.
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
            if arrival == .justBefore {
                let readBack = ProxyMatch(method: .get, path: "/account_data/m\\.secret_storage\\.default_key$")
                let limited = ReplacementResponse(
                    status: 429, body: .json(["errcode": "M_LIMIT_EXCEEDED", "error": "Try again later", "retry_after_ms": 75_000]),
                    headers: ["Retry-After": "75"])
                _ = try await app.listener.addRule(readBack, .replace(limited, forward: .never), times: 1)
            }
            let rest = try await app.listener.addRule(Self.accountData, .hold(name: "default", until: .release))
            let deadline = try #require(app.time.sleepers.first { $0.label == "form.securityActionDeadline" }?.deadline)
            let untilDeadline = deadline - app.time.continuous.now.offset
            switch arrival {
            case .justBefore:
                try await app.server.timeline.advance(by: untilDeadline - .seconds(1))
            case .atTheDeadline:
                try await app.server.timeline.advance(by: untilDeadline)
            case .longAfter:
                try await app.server.timeline.advance(by: untilDeadline)
                try await app.server.timeline.settle()
                try await app.server.timeline.advance(by: .seconds(600))
            }
            try await app.server.timeline.settle()
            let whenReleased = actions.state
            let pending = try await app.listener.pending()
            let awaited = pending.holds.count { $0 == "default" } - pending.abandoned
            try await app.listener.removeRule(rest)
            try await app.listener.removeRule(write)
            let releaseAt = app.time.continuous.now.offset
            let released = try await app.listener.release(name: "default")
            try await app.settle("the action ended") { if case .finished = actions.state { true } else { false } }
            let ended = actions.state
            let endedAt = app.time.continuous.now.offset
            let accountData: [String]
            if arrival == .justBefore, ended == .finished(made.action, .timedOut) {
                let requests = try? await app.listener.log(since: mark)
                accountData = requests?.filter { $0.path.contains("/account_data/") }.suffix(12).map { request in
                    let kind = request.path.hasSuffix("/m.secret_storage.default_key") ? "default key" : "other account data"
                    let status = request.status.map(String.init) ?? "no status"
                    return "\(request.method) \(kind): \(request.progress), \(status), faults \(request.faults)"
                } ?? ["proxy log unavailable"]
            } else {
                accountData = []
            }
            await app.act { actions.dismiss() }
            let (kept, opens) = try await RecoveryKeyLaterCapabilityTests.keptKeyOpensStorage(app, alice, scenario)
            let row = EncryptionRows.recovery(try app.securityOverview())

            // Assert
            switch arrival {
            case .justBefore:
                #expect(awaited >= 1, "no held request was still awaited when the answer was let through: \(pending)")
                #expect(releaseAt == deadline - .seconds(1))
                #expect(whenReleased == .running(made.action), "\(whenReleased)")
                if case .finished(_, .completed(.recoveryKeyCreated(let shown?))) = ended {
                    #expect(kept == shown.revealForRecovery(), "the key kept is the key the strip showed")
                } else {
                    Issue.record("""
                        \(made) ended \(ended) at \(endedAt). Released \(released) answers at \(releaseAt), \
                        action deadline \(deadline). At release: \(pending). \
                        Recent account-data requests: \(accountData)
                        """)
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
