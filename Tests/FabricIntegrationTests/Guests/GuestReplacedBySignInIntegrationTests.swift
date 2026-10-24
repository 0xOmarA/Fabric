import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A member sign-in of an unfinished guest's user (EI 1.9, 1.36): the new session replaces the guest in one step.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestReplacedBySignInIntegrationTests {
    /// With `guests: .allowedWithOperator` behind `upgrade_emulation(old_token: .revokedAtAnswer)` and the `/register`
    /// answer dropped, after the guest decrypted nio's encrypted message, read two rooms and accepted nio's direct invite,
    /// the guest becomes `softLoggedOut(.upgradeInterrupted)` with its `requested` row. A password sign-in as the guest's
    /// user through the production sign-in sheet creates a row whose `replaces` names the guest and which is `active`
    /// while the guest is `retired(.replacedAtUpgrade)`, so the registry never ends with two ownable rows of the user and
    /// "Finish creating your account" (offered only for a `softLoggedOut(.upgradeInterrupted)` guest) is no longer
    /// offered. The guest store's sessions are salvaged, so nio's earlier message decrypts in the new store; `carryHeld`
    /// publishes the held positions once (one receipt per room at the newest position, which tuwunel accepts) and the
    /// direct chat (the account's `m.direct` lists it under nio's user). The sessions pane's production
    /// `DeviceSessions` offers the guest's old device as an old session of this Mac and signs it out with the password:
    /// tuwunel no longer lists it, and the offer is answered.
    @Test func signingInAsAnUnfinishedGuestsUserReplacesTheGuest() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let nio = try await NioPeer.start(account: member, homeserver: scenario.instance.baseURL)
            let run = try await GuestRun.start(scenario)
            let encrypted = try await GuestGates.encryptedRoom(as: member, in: scenario)
            try await GuestRooms.join(encrypted, run: run)
            try await GuestRooms.waitForRooms([encrypted], of: run)
            try await nio.syncOnce()
            try await nio.syncOnce()
            let secret = try await nio.sendText("only for the guest's sessions", to: encrypted)
            let decryptedByGuest = try await GuestSalvage.waitForDecryption(secret, readers: try scenario.readers(of: run.account))
            let plain = try await GuestRooms.joinOne(run, member: member)
            let newestPlain = try await GuestRooms.send("read me", in: plain, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([secret, newestPlain], of: run)
            try await GuestPositions.markRead(secret, in: encrypted, run: run)
            try await GuestPositions.markRead(newestPlain, in: plain, run: run)
            let direct = try await GuestTombstones.directChat(as: member, with: run.row.userId, in: scenario)
            try await GuestRooms.waitForRooms([direct], of: run)
            try await GuestRooms.join(direct, run: run)
            _ = try await GuestTombstones.waitForHeld(direct, of: run)
            _ = try await GuestPositions.waitForOutbox(count: 2, of: run)
            try await scenario.proxy.emulateGuestUpgrade(
                .inPlace, oldToken: .revokedAtAnswer, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let responder = DroppingAnswerResponder(proxy: scenario.proxy, token: scenario.instance.registrationToken)
            _ = await run.upgrade.attempt(run.account, password: Passphrase("chosen-pw"), responder: responder)
            let interrupted = try await eventuallyFinds("the guest is soft logged out by the interrupted upgrade", timeout: .seconds(90)) {
                let row = try await run.current()
                return row.stage == .softLoggedOut(.upgradeInterrupted) ? row : nil
            }
            let journal = try await run.store().journal
            let mark = try await scenario.proxy.logMark()

            // Act
            let signedIn = try await scenario.signIn(user: run.row.userId.rawValue, password: "chosen-pw")
            guard case .signedIn(let created) = signedIn else {
                Issue.record("not signed in: \(signedIn)")
                await run.stop()
                await nio.stop()
                return
            }
            let newRun = try await GuestSalvage.memberRun(created, of: run)
            let memberReaders = try scenario.readers(of: created)
            try await GuestPositions.waitUntilCarried(from: run.account, in: memberReaders)
            try await GuestPositions.waitUntilPublished(in: memberReaders)
            let rows = try await scenario.registry.accounts()
            let decryptedInNewStore = try await GuestSalvage.waitForDecryption(secret, readers: try scenario.readers(of: created))
            let listedDirect = try await GuestTombstones.waitForDirect([direct], under: member.userID, run: newRun)
            let sessions = try await GuestSalvage.deviceSessions(of: newRun)
            let offered = await sessions.list()
            let removal = await sessions.signOut([run.row.deviceId], responder: SessionPasswordResponder(password: Passphrase("chosen-pw")))
            let answered = await sessions.answerOldSessions(.removed)
            let serverDevices = try await GuestSalvage.serverDevices(of: newRun)
            await run.stop()
            await nio.stop()
            let receipts = try await GuestPositions.receipts(since: mark, in: scenario)

            // Assert
            #expect(decryptedByGuest == "only for the guest's sessions")
            #expect(interrupted.access == .guest)
            #expect(journal != .none)
            let replacing = rows.first { $0.key == created }
            #expect(replacing?.replaces == .replacing(run.account))
            #expect(replacing?.stage == .active)
            #expect(replacing?.deviceId != run.row.deviceId)
            #expect(rows.first { $0.key == run.account }?.stage == .retired(.replacedAtUpgrade))
            #expect(rows.filter { $0.userId == run.row.userId && Self.isOwnable($0) }.count == 1)
            #expect(!rows.contains { $0.stage == .softLoggedOut(.upgradeInterrupted) })
            #expect(Set(receipts.compactMap { $0.path.removingPercentEncoding }) == [
                "/_matrix/client/v3/rooms/\(encrypted.rawValue)/receipt/m.read/\(secret.rawValue)",
                "/_matrix/client/v3/rooms/\(plain.rawValue)/receipt/m.read/\(newestPlain.rawValue)",
            ])
            #expect(receipts.count == 2)
            #expect(receipts.allSatisfy { $0.status == 200 })
            #expect(decryptedInNewStore == "only for the guest's sessions")
            #expect(listedDirect.contains(direct.rawValue))
            #expect(GuestSalvage.oldSession(run.row.deviceId, in: offered), "\(offered)")
            #expect(removal == .done)
            #expect(answered == .done)
            #expect(!serverDevices.contains(run.row.deviceId.rawValue), "\(serverDevices)")
            #expect(serverDevices.contains(newRun.row.deviceId.rawValue))
        }
    }

    /// Whether `row` can be owned.
    private static func isOwnable(_ row: RegisteredAccount) -> Bool {
        switch row.stage {
        case .active, .softLoggedOut: true
        case .creating, .loggingOut, .retired, .unknown: false
        }
    }
}

/// Answers the registration-token stage after making the proxy drop the answer of the request that carries it, so the
/// server performs the upgrade and the client never learns it.
struct DroppingAnswerResponder: UIAResponder {
    /// The proxy.
    let proxy: FaultProxy
    /// The registration token.
    let token: String

    /// Arms the drop, then answers.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        _ = try? await proxy.addRule(.exactPath("/_matrix/client/v3/register", method: .post), .dropAfterForward, times: 1)
        return .registrationToken(token)
    }
}

/// The user's answers to a sign-out's interactive authentication, as the sessions pane's sheet gives them: the password.
struct SessionPasswordResponder: UIAResponder {
    /// The password.
    let password: Passphrase

    /// The password for a password stage; anything else is cancelled.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        switch request.step {
        case .collectPassword: .password(password)
        default: .cancel
        }
    }
}

/// The salvage steps of the replacement scenarios.
enum GuestSalvage {
    /// Waits until the store `readers` read holds a decryption of `event`; its body.
    static func waitForDecryption(_ event: EventId, readers: ReaderPool) async throws -> String {
        try await eventuallyFinds("the store decrypted the message", timeout: .seconds(90)) {
            try await readers.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }.value
        }
    }

    /// A run of the member account `created`, owned by `run`'s runtime, with its registry row and token.
    static func memberRun(_ created: AccountKey, of run: GuestRun) async throws -> GuestRun {
        let scenario = run.scenario
        _ = try await scenario.owner(of: created, in: run.runtime)
        let row = try await scenario.row(of: created)
        guard case .token(let token, _, _) = await scenario.environment.credentials.current(for: created) else {
            throw GuestRunError.notSignedIn("no readable token for the new account")
        }
        return GuestRun(
            scenario: scenario, runtime: run.runtime, running: run.running, account: created, row: row, changes: run.changes,
            tokenText: token.revealForAuthorizationHeader())
    }

    /// The sessions pane's production `DeviceSessions` of `run`'s account, composed as Settings › Accounts composes it.
    static func deviceSessions(of run: GuestRun) async throws -> DeviceSessions {
        let scenario = run.scenario
        let owned = try await scenario.owner(of: run.account, in: run.runtime)
        let environment = scenario.environment
        let own = OwnDevice(user: run.row.userId, device: run.row.deviceId, account: run.account)
        let owner = OwnerAccess(account: run.account, coordinator: run.runtime.coordinator, attention: environment.attention, time: environment.time, feed: owned.feed)
        let operations = OwnerOperations(
            owner: owner, readers: owned.readers, feed: owned.feed,
            context: UIAContext(homeserver: run.row.homeserver, user: .user(run.row.userId.rawValue)))
        let offer = OldSessionsOffer(own: own, registry: environment.registry, paths: environment.paths, homeserver: run.row.homeserver, readers: owned.readers)
        return DeviceSessions(device: own, sender: environment.network.sender, operations: operations, offer: offer, commands: owned.submitter)
    }

    /// Whether `listing` offers `device` as an old session of this Mac that the server still lists.
    static func oldSession(_ device: DeviceId, in listing: FabricUI.DeviceListing) -> Bool {
        guard case .listed(let sessions) = listing else {
            return false
        }
        return sessions.contains { $0.id == device && $0.origin == .oldSessionOfThisMac(serverListsIt: true) }
    }

    /// The device IDs tuwunel lists for `run`'s account.
    static func serverDevices(of run: GuestRun) async throws -> [String] {
        let account = TestAccount(userID: run.row.userId, deviceID: run.row.deviceId, accessToken: run.tokenText, password: "")
        return try await run.scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), as: account)
            .requiring(status: 200..<300, path: "devices").document().root.member("devices").elements().map { try $0.decode(String.self, at: "device_id") }
    }
}
