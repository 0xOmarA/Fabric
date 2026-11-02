import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Server administration through the app's adapter (`AdminModeration`, as `AccountSettings.moderation` composes it)
/// against tuwunel, whose operator is its administrator and whose `m.account_moderation` grants lock and
/// suspend to administrators only (R164): the administrator locks, unlocks, suspends and reads whois of a user of the
/// server; nobody is offered moderation of a remote user, and a user who is no administrator is offered none.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct AdminModerationIntegrationTests {
    /// Lock: the state reads locked and Bob's own requests are refused `M_USER_LOCKED`; unlock: the state reads unlocked.
    @Test func adminLocksAndUnlocksAUserThroughTheApp() async throws {
        try await AccountPolicyRun.with(signedIn: .administrator) { run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")
            let moderation = run.moderation

            // Act
            let offered = await moderation.availability(for: bob.userID)
            let locked = await moderation.setLocked(.on, for: bob.userID)
            let lockedState = await moderation.state(of: bob.userID)
            let whoami = try await run.scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: bob)
            let unlocked = await moderation.setLocked(.off, for: bob.userID)
            let unlockedState = await moderation.state(of: bob.userID)

            // Assert
            #expect(offered == .offered([.lock, .suspend]))
            #expect([locked, unlocked] == [.done, .done])
            #expect(lockedState == .read(ModerationState(lock: .known(.on), suspension: .known(.off))))
            #expect(whoami.text.contains("M_USER_LOCKED"))
            #expect(unlockedState == .read(ModerationState(lock: .known(.off), suspension: .known(.off))))
        }
    }

    /// Suspend and unsuspend: the state reads suspended, then not.
    @Test func adminSuspendsAUserThroughTheApp() async throws {
        try await AccountPolicyRun.with(signedIn: .administrator) { run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")
            let moderation = run.moderation

            // Act
            let suspended = await moderation.setSuspended(.on, for: bob.userID)
            let suspendedState = await moderation.state(of: bob.userID)
            let lifted = await moderation.setSuspended(.off, for: bob.userID)
            let liftedState = await moderation.state(of: bob.userID)

            // Assert
            #expect([suspended, lifted] == [.done, .done])
            #expect(suspendedState == .read(ModerationState(lock: .known(.off), suspension: .known(.on))))
            #expect(liftedState == .read(ModerationState(lock: .known(.off), suspension: .known(.off))))
        }
    }

    /// Whois of Bob, who has made requests: the report names Bob and lists the connection tuwunel recorded, under the
    /// session key tuwunel uses for every session (empty, so unattributed).
    @Test func adminWhoisListsTheUsersConnections() async throws {
        try await AccountPolicyRun.with(signedIn: .administrator) { run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")
            _ = try await run.scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: bob)

            // Act
            let reading = await run.moderation.whois(of: bob.userID)

            // Assert
            guard case .read(let report) = reading else {
                Issue.record("whois was not read: \(reading)")
                return
            }
            #expect(report.user == bob.userID)
            #expect(report.devices.map(\.device) == [.unattributed])
            #expect(report.devices.flatMap(\.connections).compactMap(\.ip).isEmpty == false)
        }
    }

    /// A user who is no administrator is offered nothing (tuwunel lists no `m.account_moderation` for them), nobody is
    /// offered moderation of a remote user, neither change sends a `PUT /admin/...`, and the server refuses their whois
    /// as from someone who is no administrator (`M_FORBIDDEN`).
    @Test func moderationIsNotOfferedToANonAdminOrForARemoteUser() async throws {
        try await AccountPolicyRun.with(signedIn: .member) { run in
            // Arrange
            let administrator = try #require(run.administrator)
            let remote = try UserId("@someone:remote.example")
            let moderation = run.moderation

            // Act
            let local = await moderation.availability(for: administrator.userID)
            let elsewhere = await moderation.isOffered(for: remote)
            let lockLocal = await moderation.setLocked(.on, for: administrator.userID)
            let lockRemote = await moderation.setLocked(.on, for: remote)
            let puts = try await run.requests { $0.method == "PUT" && $0.path.contains("/admin/") }
            let whois = await moderation.whois(of: administrator.userID)

            // Assert
            #expect(local == .notOffered(.notGranted))
            #expect(elsewhere == false)
            #expect(lockLocal == .notPermittedByServer)
            #expect(lockRemote == .notPermittedByServer)
            #expect(puts.isEmpty)
            #expect(whois == .failed(.notAnAdministrator))
        }
    }
}
