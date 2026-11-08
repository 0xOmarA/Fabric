import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Synchronization
import Testing

/// A member sign-in of an unfinished guest's user replaces the guest (EI 1.9, 1.36; DC 9.10), in process on a
/// `LifecycleMac`: the production `ProcessRuntime` of the app over one data root, whose requests go through the
/// production `RequestCoordinator` to `MemoryHomeserver`'s `ServerModel` on the Mac's manual clock, which moves only when
/// a settle has nothing left but time (`LifecycleProcess.settle`). The server upgrades the guest in place and refuses its
/// token from the stage answer on, and the answer is lost on the way back, so the guest is
/// `softLoggedOut(.upgradeInterrupted)` with its `requested` journal row: the user's password now signs in, and the
/// sign-in completes through the production `GrantCompletion` (the completion the sign-in sheet's `SignInComposition`
/// builds) as `replacingGuest`.
///
/// The server-facing facts these tests lean on are `FakeServerModelInteropTests`' (the model's upgrade and invite
/// rules) and `GuestServerInteropTests`' (tuwunel's guest answers).
@Suite(.scratchDirectory)
struct GuestReplacementTests {
    /// The guest read Bob's room up to an older message, then up to a newer one, and its upgrade was interrupted; the
    /// app quit. A yielding guest owner still holds the guest store's `owner.lock` (the test's own fenced writer) and
    /// commits the older position back into the outbox. The app launches, the user signs in, and the member's store
    /// starts `sync.carryHeld`: the guest store's owner can still commit, so the carry waits (nothing carried, no receipt
    /// sent). The previous owner then commits the newer position and releases the lock; the carry applies it once, and
    /// the server gets exactly one read receipt for the room, at the newer message. A carry that does not wait for the
    /// lock carries the older position at once and never sends the newer one.
    @Test func aPositionTheGuestsYieldingOwnerCommitsWhileTheCarryWaitsIsPublishedOnceAtTheNewerEvent() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .inPlace(.revokedBeforeAnswer))
        mac.server.addRoute(LifecycleMac.receipts)
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))

        // Act
        let round = try await YieldingCarryRound.run(guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.interrupted)
        #expect(round.carriedWhileHeld == [])
        #expect(round.receiptsWhileHeld == [])
        #expect(round.carried == [guest.key])
        #expect(round.receipts == [round.newerReceipt])
        #expect(round.ledgerViolations == [])
    }

    /// The guest decrypted Bob's encrypted message, read it and the newest message of a plain room, accepted Bob's
    /// direct invite (held on the Mac under Bob), and its upgrade was interrupted. The user signs in: the new row records
    /// the guest in `replaces` and is `active` while the guest is `retired(.replacedAtUpgrade)`, on another device, so
    /// the registry holds one ownable row of the user and no `softLoggedOut(.upgradeInterrupted)` row ("Finish creating
    /// your account" is offered for no row). The guest store's Megolm sessions are salvaged, so Bob's earlier message
    /// decrypts in the new store; `sync.carryHeld` publishes the held positions once, one receipt per room at the
    /// position the guest read, each answered 200, and the direct chat: the account's `m.direct` on the server lists it
    /// under Bob. The sessions pane's production `DeviceSessions` offers the guest's old device as an old session of this
    /// Mac and signs it out with the password (the server's interactive authentication of `POST /delete_devices`, scripted
    /// in the test), and the offer is answered.
    @Test func aMemberSignInOfAnInterruptedGuestsUserReplacesItAndCarriesItsKeysPositionsAndDirectChat() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .inPlace(.revokedBeforeAnswer))
        mac.server.addRoute(LifecycleMac.receipts)
        let guest = try await GuestSeed.signIn(on: mac)
        let deletions = DeviceDeletions(model: mac.model, user: guest.model.userId)
        for route in deletions.routes {
            mac.server.addRoute(route)
        }
        let bobAccount = try mac.model.registerUser("bob")
        let bob = try InProcessPeer(connection: mac.server, account: bobAccount)
        try await bob.uploadKeys()

        // Act
        let round = try await ReplacingSignInRound.run(guest: guest, bob: bob, bobAccount: bobAccount, deletions: deletions, on: mac)

        // Assert
        #expect(round.decryptedByGuest == ReplacingSignInRound.secret)
        #expect(round.interruptedJournal == .found(.requested))
        #expect(round.replacing?.replaces == .replacing(guest.key))
        #expect(round.replacing?.stage == .active)
        #expect(round.replacing?.access == .member)
        #expect(round.replacing?.deviceId != guest.model.deviceId)
        #expect(round.guestStage == .retired(.replacedAtUpgrade))
        #expect(round.ownableRowsOfTheUser == 1)
        #expect(round.interruptedRows == 0)
        #expect(round.decryptedInNewStore == ReplacingSignInRound.secret)
        #expect(Set(round.receipts) == Set(round.expectedReceipts))
        #expect(round.receipts.count == 2)
        #expect(round.receiptStatuses == [200, 200])
        #expect(round.directUnderBob == [round.direct.rawValue])
        #expect(round.offeredOldSessions == ["\(guest.model.deviceId.rawValue) listed"])
        #expect(round.signOut == .done)
        #expect(round.deletedDevices == [[guest.model.deviceId.rawValue]])
        #expect(round.offerAnswered)
        #expect(round.ledgerViolations == [])
    }
}

/// The interrupted upgrade both tests start from, and the reads they share.
enum InterruptedUpgrade {
    /// Starts the guest's upgrade, which the server performs in place, holding its answer and refusing the guest's
    /// token from the stage answer on; a message of Bob's in `room` ends the guest's long poll, whose next `/sync` meets
    /// the refusal, so the guest becomes `softLoggedOut(.upgradeInterrupted)`. The held answer is then lost (the
    /// connection drops): the attempt's recovery asks `whoami` with the refused token and leaves the journal's
    /// `requested` row. Returns whether the guest ended interrupted.
    static func interrupt(_ guest: GuestSeed, waking room: RoomId, bob: InProcessPeer, in app: LifecycleProcess, on mac: LifecycleMac) async throws
        -> Bool
    {
        let upgrade = app.upgrade
        let attempt = mac.time.activity.root("test.upgrade") {
            await upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
        }
        try await app.settle()
        _ = try await bob.send(text: "wake", in: room)
        let interrupted = AccountStage.softLoggedOut(.upgradeInterrupted)
        try await app.settle { try await stage(of: guest.key, in: app) == interrupted }
        var lost = false
        mac.server.update { context in
            for parked in context.parked where parked.request.method == .post && parked.request.path == "/_matrix/client/v3/register" {
                context.answer(parked.exchange, with: .fault(.connectionLost))
                lost = true
            }
        }
        try await app.settle()
        _ = await attempt.value
        let end = try await stage(of: guest.key, in: app)
        return lost && end == interrupted
    }

    /// `account`'s stage now.
    static func stage(of account: AccountKey, in app: LifecycleProcess) async throws -> AccountStage? {
        guard case .found(let row) = try await app.registry.account(account) else {
            return nil
        }
        return row.stage
    }

    /// Signs in the guest's user on `device` through the production `GrantCompletion`, as the sign-in sheet completes a
    /// password sign-in, and returns the created account.
    static func signIn(as device: ModelAccount, in app: LifecycleProcess, on mac: LifecycleMac) async throws -> AccountKey {
        let session = try LifecycleMac.memberSession(of: device)
        let creation = AccountCreation(stores: AppStoreCreation(environment: app.environment), recovery: app.environment.creationRecovery)
        let completion = GrantCompletion(creation: creation, registry: app.registry, queue: app.environment.guestUpgrades)
        let created = try await tracked("test.signIn", in: app, on: mac) { () async -> Result<AccountKey, AccountCreationFailure> in
            do throws(AccountCreationFailure) {
                return .success(try await completion.complete(.member(session)))
            } catch {
                return .failure(error)
            }
        }
        let account = try created.get()
        mac.model.bind(account, to: device)
        return account
    }

    /// Runs `work` as a task of the Mac's tracked activity, as the window's call runs in the app, and settles until it
    /// ended: every wait of `work` is one the settle sees, so the clock moves only when `work` and the process are
    /// parked with nothing left but time. Throws as stuck when it does not end within the settle's bound.
    static func tracked<Value: Sendable>(
        _ label: String, in app: LifecycleProcess, on mac: LifecycleMac, _ work: @escaping @Sendable () async -> Value
    ) async throws -> Value {
        let result = Mutex<Value?>(nil)
        _ = mac.time.activity.root(label) {
            let value = await work()
            result.withLock { $0 = value }
        }
        try await app.settle { result.withLock { $0 } != nil }
        guard let value = result.withLock({ $0 }) else {
            throw LifecycleFailure.unexpected("\(label) did not end")
        }
        return value
    }

    /// The read-receipt requests among `exchanges`, as `room event`, with their answers' statuses.
    static func receipts(in exchanges: [ServerExchange]) -> [ReceiptRequest] {
        exchanges.compactMap { exchange -> ReceiptRequest? in
            let parts = exchange.request.path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            guard exchange.request.method == .post, parts.count == 8, parts[3] == "rooms", parts[5] == "receipt", parts[6] == "m.read" else {
                return nil
            }
            let status: Int? =
                switch exchange.disposition {
                case .answered(let status, _): status
                case .parked, .failed, .withdrawn, .undeliverable, .callerDied: nil
                }
            return ReceiptRequest(target: "\(parts[4]) \(parts[7])", status: status)
        }
    }

    /// The sources the member store `account` recorded as carried.
    static func carried(into account: AccountKey, in app: LifecycleProcess) async throws -> [AccountKey] {
        try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(CarriedFromKeys.all, NoBindings())
        }.value.map { try AccountKey($0) }
    }

    /// Submits `payload` on `room`'s serial lane into `account`'s inbox as the window does, and settles.
    static func submit<Payload: CommandPayload>(_ payload: Payload, in room: RoomId, as account: AccountKey, app: LifecycleProcess) async throws {
        try await RemovalRound.submit(payload, lane: .serial(.room(room)), as: account, in: app)
        try await app.settle()
    }

    /// Marks `room` read up to `event` as the guest, as the timeline's read marking does.
    static func markRead(_ event: EventId, in room: RoomId, as account: AccountKey, app: LifecycleProcess) async throws {
        try await submit(
            MarkReadCommand(room: room, event: event, thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)),
            in: room, as: account, app: app)
    }
}

/// One read-receipt request the server received.
struct ReceiptRequest: Sendable, Equatable {
    /// `room event`.
    let target: String
    /// Its answer's status, if it was answered.
    let status: Int?
}

/// The carry against a guest store whose previous owner can still commit, and what it published.
struct YieldingCarryRound: Sendable {
    /// Whether the upgrade left the guest `softLoggedOut(.upgradeInterrupted)`.
    let interrupted: Bool
    /// The sources the member store carried while the previous owner held the lock.
    let carriedWhileHeld: [AccountKey]
    /// The receipts sent while it held the lock, as `room event`.
    let receiptsWhileHeld: [String]
    /// The sources carried at the end.
    let carried: [AccountKey]
    /// The receipts sent in all, as `room event`.
    let receipts: [String]
    /// The receipt the newer position stands for.
    let newerReceipt: String
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Runs the round on `mac`.
    static func run(guest: GuestSeed, bob: InProcessPeer, on mac: LifecycleMac) async throws -> YieldingCarryRound {
        let ran = try await mac.incarnation { life -> YieldingCarryRound in
            let first = try await life.launch(.app)
            try await first.settle(owning: guest.key)
            let room = try await bob.createRoom(inviting: [guest.model.userId], encrypted: false)
            try await first.settle()
            try await InterruptedUpgrade.submit(MembershipCommand(room: room, action: .join(via: [])), in: room, as: guest.key, app: first)
            let older = try await bob.send(text: "older", in: room)
            let newer = try await bob.send(text: "newer", in: room)
            try await first.settle()
            try await InterruptedUpgrade.markRead(older, in: room, as: guest.key, app: first)
            let olderPosition = try await HeldReadPosition.read(at: older, of: guest.key, in: first)
            try await InterruptedUpgrade.markRead(newer, in: room, as: guest.key, app: first)
            let newerPosition = try await HeldReadPosition.read(at: newer, of: guest.key, in: first)
            let interrupted = try await InterruptedUpgrade.interrupt(guest, waking: room, bob: bob, in: first, on: mac)
            try await first.quit()
            let previousOwner = try await YieldingGuestOwner.take(guest.key, in: try await life.heldApp().environment)
            try await previousOwner.commit(olderPosition, in: room, at: mac.time.timeSource)
            let app = try await life.launch(.app)
            try await app.settle()
            let member = try await InterruptedUpgrade.signIn(as: try mac.model.addDevice(for: guest.model), in: app, on: mac)
            try await app.settle()
            let carriedWhileHeld = try await InterruptedUpgrade.carried(into: member, in: app)
            let receiptsWhileHeld = InterruptedUpgrade.receipts(in: mac.server.exchanges).map(\.target)
            try await previousOwner.commit(newerPosition, in: room, at: mac.time.timeSource)
            await previousOwner.release()
            try await app.settle {
                let carried = try await InterruptedUpgrade.carried(into: member, in: app)
                return !carried.isEmpty && !InterruptedUpgrade.receipts(in: mac.server.exchanges).isEmpty
            }
            let carried = try await InterruptedUpgrade.carried(into: member, in: app)
            try await app.quit()
            return YieldingCarryRound(
                interrupted: interrupted, carriedWhileHeld: carriedWhileHeld, receiptsWhileHeld: receiptsWhileHeld, carried: carried,
                receipts: InterruptedUpgrade.receipts(in: mac.server.exchanges).map(\.target), newerReceipt: "\(room.rawValue) \(newer.rawValue)",
                ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }
}

/// The replacing sign-in of an interrupted guest's user, and what the new account holds.
struct ReplacingSignInRound: Sendable {
    /// Bob's encrypted message.
    static let secret = "only for the guest's sessions"

    /// The body the guest's store decrypted before the upgrade.
    let decryptedByGuest: String?
    /// The guest's journal once interrupted.
    let interruptedJournal: GuestUpgradeLookup
    /// The row the sign-in created.
    let replacing: RegisteredAccount?
    /// The guest's stage at the end.
    let guestStage: AccountStage?
    /// The user's ownable rows at the end.
    let ownableRowsOfTheUser: Int
    /// Rows `softLoggedOut(.upgradeInterrupted)` at the end.
    let interruptedRows: Int
    /// The body the new store decrypted.
    let decryptedInNewStore: String?
    /// The receipts the server got, as `room event`.
    let receipts: [String]
    /// Their answers' statuses.
    let receiptStatuses: [Int?]
    /// The receipts the guest's read positions stand for.
    let expectedReceipts: [String]
    /// The direct chat.
    let direct: RoomId
    /// The rooms the account's `m.direct` lists under Bob.
    let directUnderBob: [String]
    /// The old sessions of this Mac the pane listed, as `device listed|unlisted`.
    let offeredOldSessions: [String]
    /// The sign-out's outcome.
    let signOut: DeviceManagementOutcome
    /// The device lists the server's authenticated `delete_devices` removed.
    let deletedDevices: [[String]]
    /// Whether the old-sessions offer was answered.
    let offerAnswered: Bool
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Runs the round on `mac`.
    static func run(guest: GuestSeed, bob: InProcessPeer, bobAccount: ModelAccount, deletions: DeviceDeletions, on mac: LifecycleMac) async throws
        -> ReplacingSignInRound
    {
        let ran = try await mac.incarnation { life -> ReplacingSignInRound in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let encrypted = try await bob.createRoom(inviting: [guest.model.userId], encrypted: true)
            let plain = try await bob.createRoom(inviting: [guest.model.userId], encrypted: false)
            try await app.settle()
            try await InterruptedUpgrade.submit(MembershipCommand(room: encrypted, action: .join(via: [])), in: encrypted, as: guest.key, app: app)
            try await InterruptedUpgrade.submit(MembershipCommand(room: plain, action: .join(via: [])), in: plain, as: guest.key, app: app)
            _ = try await bob.sync()
            let secret = try await bob.send(text: Self.secret, in: encrypted)
            let readMe = try await bob.send(text: "read me", in: plain)
            try await app.settle()
            let decryptedByGuest = try await Self.decrypted(secret, in: guest.key, app: app)
            try await InterruptedUpgrade.markRead(secret, in: encrypted, as: guest.key, app: app)
            try await InterruptedUpgrade.markRead(readMe, in: plain, as: guest.key, app: app)
            let direct = try await Self.directInvite(from: bobAccount, to: guest.model.userId, on: mac)
            try await app.settle()
            try await InterruptedUpgrade.submit(MembershipCommand(room: direct, action: .join(via: [])), in: direct, as: guest.key, app: app)
            _ = try await InterruptedUpgrade.interrupt(guest, waking: plain, bob: bob, in: app, on: mac)
            let journal = try await app.owner(of: guest.key).readers.read { snapshot throws(StoreFailure) in
                try GuestUpgradeRecord.read(in: snapshot)
            }.value
            let member = try await InterruptedUpgrade.signIn(as: try mac.model.addDevice(for: guest.model), in: app, on: mac)
            try await app.settle {
                let carried = try await InterruptedUpgrade.carried(into: member, in: app)
                let decrypted = try await Self.decrypted(secret, in: member, app: app)
                return !carried.isEmpty && InterruptedUpgrade.receipts(in: mac.server.exchanges).count >= 2 && decrypted != nil
            }
            let directUnderBob = try await Self.directRooms(under: bobAccount.userId, of: member, in: app, on: mac)
            let offered = try await app.oldSessions(of: member)
            let sessions = try await app.deviceSessions(of: member)
            let signOut = try await InterruptedUpgrade.tracked("test.signOut", in: app, on: mac) {
                await sessions.signOut([guest.model.deviceId], responder: PasswordAnswer(password: LifecycleMac.password))
            }
            let answered = try await app.answerOldSessions(.removed, of: member)
            let decryptedInNewStore = try await Self.decrypted(secret, in: member, app: app)
            let rows = try await app.registry.accounts()
            let receipts = InterruptedUpgrade.receipts(in: mac.server.exchanges)
            try await app.quit()
            return ReplacingSignInRound(
                decryptedByGuest: decryptedByGuest, interruptedJournal: journal, replacing: rows.first { $0.key == member },
                guestStage: rows.first { $0.key == guest.key }?.stage,
                ownableRowsOfTheUser: rows.filter { $0.userId == guest.model.userId && $0.stage.isOwnable }.count,
                interruptedRows: rows.filter { $0.stage == .softLoggedOut(.upgradeInterrupted) }.count, decryptedInNewStore: decryptedInNewStore,
                receipts: receipts.map(\.target), receiptStatuses: receipts.map(\.status),
                expectedReceipts: ["\(encrypted.rawValue) \(secret.rawValue)", "\(plain.rawValue) \(readMe.rawValue)"], direct: direct,
                directUnderBob: directUnderBob, offeredOldSessions: offered, signOut: signOut, deletedDevices: deletions.deleted,
                offerAnswered: answered, ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// The body `account`'s store holds for `event`'s decryption, nil while it holds none.
    private static func decrypted(_ event: EventId, in account: AccountKey, app: LifecycleProcess) async throws -> String? {
        try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }.value
    }

    /// Bob creates a direct chat inviting `user` (`is_direct`), as a client's "message this person" does; the room.
    private static func directInvite(from bob: ModelAccount, to user: UserId, on mac: LifecycleMac) async throws -> RoomId {
        let body: JSONValue = ["preset": "private_chat", "is_direct": true, "invite": [.string(user.rawValue)]]
        let reply = await mac.server.exchange(
            ServerRequest(.post, "/_matrix/client/v3/createRoom", body: .bytes(body.encoded()), caller: .bearer(bob.accessToken)))
        guard case .answered(let answer) = reply, answer.status == 200,
            let room = try? JSONDocument.parse(answer.body).root.decode(String.self, at: "room_id")
        else {
            throw LifecycleFailure.unexpected("Bob's direct chat was not created: \(reply)")
        }
        return try RoomId(room)
    }

    /// The rooms `account`'s `m.direct` on the server lists under `user`, read with the account's own token.
    private static func directRooms(under user: UserId, of account: AccountKey, in app: LifecycleProcess, on mac: LifecycleMac) async throws
        -> [String]
    {
        guard case .found(let row) = try await app.registry.account(account) else {
            throw LifecycleFailure.noRow(account)
        }
        let own = row.userId.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? row.userId.rawValue
        let reply = await mac.server.exchange(
            ServerRequest(.get, "/_matrix/client/v3/user/\(own)/account_data/m.direct", caller: .account(account)))
        guard case .answered(let answer) = reply, answer.status == 200,
            let listed = try? JSONDocument.parse(answer.body).root.decode([String].self, at: JSONKey(user.rawValue))
        else {
            return []
        }
        return listed
    }
}

/// `POST /delete_devices` and `GET /devices` as a server answers them (CS API, interactive authentication), which the
/// model does not serve: a deletion without `auth` gets the 401 challenge of the password stage, one with the user's
/// password is answered 200 and its devices are deleted, any other is refused 401; the device list is the model's
/// devices of `user` without the deleted ones, so the sessions pane's re-read after a sign-out finds the device gone.
final class DeviceDeletions: Sendable {
    /// The device lists removed, in order.
    private let removed = Mutex<[[String]]>([])
    /// The model whose devices are listed.
    private let model: ServerModel
    /// The user whose devices are listed.
    private let user: UserId

    /// The routes for `user`'s devices on `model`.
    init(model: ServerModel, user: UserId) {
        self.model = model
        self.user = user
    }

    /// The device lists removed so far.
    var deleted: [[String]] {
        removed.withLock { $0 }
    }

    /// Records `devices` as removed.
    private func record(_ devices: [String]) {
        removed.withLock { $0.append(devices) }
    }

    /// Both routes.
    var routes: [MemoryRoute] {
        [deletion, listing]
    }

    /// `POST /delete_devices`.
    private var deletion: MemoryRoute {
        MemoryRoute("test.deleteDevices", serving: RequestPattern(.post, "/_matrix/client/v3/delete_devices")) { [self] request, _ in
            guard case .parsed(let document) = request.body.json, let body = try? document.root.value() else {
                return .answer(.response(.matrixError(status: 400, errcode: "M_NOT_JSON", message: "not JSON")))
            }
            guard let auth = body.field("auth") else {
                return .answer(.response(Self.challenge))
            }
            guard auth.field("type")?.textValue == "m.login.password", auth.field("session")?.textValue == Self.session,
                auth.field("password")?.textValue == LifecycleMac.password.revealForAuthentication()
            else {
                return .answer(.response(.matrixError(status: 401, errcode: "M_FORBIDDEN", message: "wrong password")))
            }
            let devices = body.field("devices")?.arrayElements?.compactMap(\.textValue) ?? []
            self.record(devices)
            return .answer(.response(.ok([:])))
        }
    }

    /// `GET /devices`: the model's devices of the user that were not deleted.
    private var listing: MemoryRoute {
        MemoryRoute("test.listDevices", serving: LifecycleMac.devices) { [self] _, _ in
            let gone = Set(self.deleted.joined())
            let listed: [JSONValue] = self.model.devices(of: self.user).filter { !gone.contains($0.id.rawValue) }.map { device in
                ["device_id": .string(device.id.rawValue)]
            }
            return .answer(.response(.ok(["devices": .array(listed)])))
        }
    }

    /// The interactive-authentication session of the challenge.
    static let session = "delete-devices-session"

    /// The challenge: the password stage.
    static var challenge: ServerResponse {
        .json(status: 401, ["session": .string(session), "flows": [["stages": ["m.login.password"]]], "params": [:]])
    }
}

/// The user's answer to a sign-out's interactive authentication, as the sessions pane's sheet gives it: the password.
struct PasswordAnswer: UIAResponder {
    /// The password.
    let password: Passphrase

    /// The password, whatever the stage.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .password(password)
    }
}

/// A held read position of the guest store, as its outbox row holds it.
struct HeldReadPosition: Sendable, SQLRowDecodable {
    /// The event's integer.
    let event: Int64
    /// The event's order key.
    let key: [UInt8]

    /// Decodes `event_nid, desired_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.int64(0)
        key = try row.blob(1)
    }

    /// The guest's outbox row of its public read receipt at `event`.
    static func read(at event: EventId, of account: AccountKey, in app: LifecycleProcess) async throws -> HeldReadPosition {
        let rows = try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(HeldReadPositionQuery.atEvent, event.rawValue)
        }.value
        guard let row = rows.first else {
            throw LifecycleFailure.unexpected("the guest's outbox holds no read position at \(event.rawValue)")
        }
        return row
    }
}

/// The guest store's previous owner while it yields: the test holds the store's `owner.lock` through a fenced writer of
/// its own and commits held positions as that owner's last transactions would.
struct YieldingGuestOwner: Sendable {
    /// The writer, proof that this owner holds the store.
    let writer: FencedWriter

    /// Takes `account`'s `owner.lock` as the app would, after its custody check, over `environment`'s data root and
    /// Keychain.
    static func take(_ account: AccountKey, in environment: RuntimeEnvironment) async throws -> YieldingGuestOwner {
        let custody = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        guard case .usable = await custody.check(account, deadline: .background) else {
            throw LifecycleFailure.unexpected("the guest store's custody check did not pass")
        }
        let store = StoreLocation(root: environment.paths, account: account)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: environment.custodian.sealingKey(for: account), feed: ChangeFeed())
        return YieldingGuestOwner(writer: writer)
    }

    /// Commits `position` as `room`'s held read position, dated on `time`.
    func commit(_ position: HeldReadPosition, in room: RoomId, at time: TimeSource) async throws {
        let now = time.continuousNow
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try txn.execute(HeldReadPositionMove.move, Parameters(position.event, position.key, room.rawValue), effect: .bookkeeping)
        }
    }

    /// Releases the lock: the owner's yield is over.
    func release() async {
        await writer.release()
    }
}

/// The guest outbox's public read receipt at an event.
private enum HeldReadPositionQuery: StoreQuery {
    /// By event ID.
    case atEvent

    /// The event ID.
    typealias Bindings = String
    /// The row.
    typealias Row = HeldReadPosition

    /// The SQL: kind 1 is a public read receipt.
    var sql: StaticString {
        """
        SELECT o.event_nid, o.desired_key FROM receipt_outbox AS o JOIN event_ref AS e ON e.event_nid = o.event_nid
        WHERE e.event_id = ?1 AND o.kind = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Sets a room's held read position.
private enum HeldReadPositionMove: StoreStatement {
    /// To an event at its key.
    case move

    /// The event's integer, its key and the room ID.
    typealias Bindings = Parameters<Int64, [UInt8], String>

    /// The SQL: kind 1 is a public read receipt.
    var sql: StaticString {
        """
        UPDATE receipt_outbox SET event_nid = ?1, desired_key = ?2
        WHERE kind = 1 AND room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?3)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The retired guest stores `sync.carryHeld` recorded (DC 9.10).
private enum CarriedFromKeys: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One account key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT account_key FROM carried_from ORDER BY account_key" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

