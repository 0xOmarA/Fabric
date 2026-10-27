import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A locked or suspended account in the production app (client-server API "Account locking" and "Account
/// suspension"; EI 1.11; backbone 4.3, 5.1; CR-W0-17): the window's account surface submits work as the window does,
/// the composed runtime's coordinator classifies the scripted wire's answers (the spec's bodies, `M_USER_LOCKED` as a
/// 401 with `soft_logout: true`, `M_USER_SUSPENDED` as a 403), and the owner's engine, sync loop and restriction release
/// act on them. Weaker oracle: the answers are scripted as a spec-following server sends them; tuwunel cannot lock or
/// suspend an account through its client API.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct AccountRestrictionCompositionTests {
    /// The room a refused send goes to.
    static let refusedRoom = try! RoomId("!room0:fabric.test")
    /// Another room the account acts in.
    static let otherRoom = try! RoomId("!room1:fabric.test")
    /// The path of every `/sync` request.
    static let syncPath = "/_matrix/client/v3/sync"
    /// The spec's answer to a locked account (`401`, `soft_logout: true`).
    static let lockedBody = #"{"errcode":"M_USER_LOCKED","error":"This account has been locked","soft_logout":true}"#
    /// How long sync backs off after its first refused `/sync` while the account is locked: the maintenance profile's
    /// first delay, 2 s with the scene's fixed jitter (DC 6.3 failure table, backbone 4.6).
    static let lockedBackoff = RetryPolicy.backoff(profile: .maintenance, attempt: .first, jitter: .none)
    /// The spec's answer to a suspended account's refused action (`403`).
    static let suspendedBody = #"{"errcode":"M_USER_SUSPENDED","error":"You cannot perform this action while suspended."}"#

    /// A message refused with `403 M_USER_SUSPENDED` parks `accountRestricted`, and only it: a redaction in another room
    /// goes out while it waits (the spec lets a suspended user redact), the refused send is not retried, and the account's
    /// restriction reads suspended.
    @Test func suspendedSendParksAccountRestrictedAndOtherLanesContinue() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let sendPrefix = Self.sendPrefix(Self.refusedRoom)
        let target = try EventId("$m1-0:fabric.test")
        let redactPrefix = "/_matrix/client/v3/rooms/\(Self.otherRoom.rawValue)/redact/\(target.rawValue)/"
        transport.answer(.put, pathPrefix: sendPrefix, status: 403, body: Self.suspendedBody)
        transport.answer(.put, pathPrefix: redactPrefix, status: 200, body: #"{"event_id":"$redaction:fabric.test"}"#)
        let surface = open.session.surface
        let send = Self.message("refused", in: Self.refusedRoom)
        _ = try await surface.sends.submit(send, origin: .ui)
        _ = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { $0 == .parked(.accountRestricted) }
        let redaction = RedactCommand(room: Self.otherRoom, target: .event(target), reason: .none, transaction: .generate())

        // Act
        _ = try await surface.commands.submit(try Command(redaction, lane: .serial(.room(Self.otherRoom)), origin: .ui))
        let redacted = await Self.queue(of: redaction.transaction, in: Self.otherRoom, surface: surface) { $0 == .finished }
        let parked = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { _ in true }
        let restriction = try await Self.runtime(open).restrictions.current
        let sends = transport.paths(.put, prefix: sendPrefix)
        let redactions = transport.paths(.put, prefix: redactPrefix)
        await open.close()

        // Assert
        #expect(redacted == .finished)
        #expect(redactions == [redactPrefix + redaction.transaction.rawValue])
        #expect(parked == .parked(.accountRestricted))
        #expect(sends == [sendPrefix + send.transaction.rawValue])
        #expect(restriction == .restricted(.suspended))
    }

    /// A send refused with `403 M_USER_SUSPENDED` parks; once the server lifts the suspension, the user's Try Again
    /// (`IntentControl.reopen` written by the owner, as the queue's handler writes it) sends it, and that answer of the
    /// refused kind proves the suspension lifted: the account reads unrestricted at once, an hour before the owner's
    /// next probe (CR-W0-18).
    @Test func suspensionLiftsWhenTheUserRetriesTheParkedSend() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let sendPrefix = Self.sendPrefix(Self.refusedRoom)
        transport.answer(.put, pathPrefix: sendPrefix, status: 403, body: Self.suspendedBody)
        let surface = open.session.surface
        let runtime = try await Self.runtime(open)
        let send = Self.message("tried again", in: Self.refusedRoom)
        let receipt = try await surface.sends.submit(send, origin: .ui)
        let parked = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { $0 == .parked(.accountRestricted) }
        let whileSuspended = runtime.restrictions.current
        transport.answer(.put, pathPrefix: sendPrefix, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        let reopened = try await surface.owner.write { txn throws(StoreFailure) in try control.reopen(IntentID(receipt.id), in: &txn) }
        let sent = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { $0 == .finished }
        let afterwards = runtime.restrictions.current
        await open.close()

        // Assert
        #expect(parked == .parked(.accountRestricted))
        #expect(whileSuspended == .restricted(.suspended))
        #expect(reopened == .reopened)
        #expect(sent == .finished)
        #expect(afterwards == .unrestricted)
    }

    /// Two sends in two rooms are refused with `403 M_USER_SUSPENDED` and park. After the server lifts the suspension,
    /// the user tries the first one again: its answer proves the suspension lifted, and the other room's parked send is
    /// reopened at once and sent with its original transaction ID, without waiting for the owner's hourly probe
    /// (CR-W0-18).
    @Test func suspensionLiftedByTheUsersRetryReleasesTheOtherParkedSend() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let retriedPrefix = Self.sendPrefix(Self.refusedRoom)
        let waitingPrefix = Self.sendPrefix(Self.otherRoom)
        transport.answer(.put, pathPrefix: retriedPrefix, status: 403, body: Self.suspendedBody)
        transport.answer(.put, pathPrefix: waitingPrefix, status: 403, body: Self.suspendedBody)
        let surface = open.session.surface
        let runtime = try await Self.runtime(open)
        let retried = Self.message("retried", in: Self.refusedRoom)
        let waiting = Self.message("waiting", in: Self.otherRoom)
        let receipt = try await surface.sends.submit(retried, origin: .ui)
        _ = try await surface.sends.submit(waiting, origin: .ui)
        _ = await Self.queue(of: retried.transaction, in: Self.refusedRoom, surface: surface) { $0 == .parked(.accountRestricted) }
        _ = await Self.queue(of: waiting.transaction, in: Self.otherRoom, surface: surface) { $0 == .parked(.accountRestricted) }
        transport.answer(.put, pathPrefix: retriedPrefix, status: 200, body: #"{"event_id":"$retried:fabric.test"}"#)
        transport.answer(.put, pathPrefix: waitingPrefix, status: 200, body: #"{"event_id":"$waited:fabric.test"}"#)
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        _ = try await surface.owner.write { txn throws(StoreFailure) in try control.reopen(IntentID(receipt.id), in: &txn) }
        let released = await Self.queue(of: waiting.transaction, in: Self.otherRoom, surface: surface) { $0 == .finished }
        let waitingSends = transport.paths(.put, prefix: waitingPrefix)
        let afterwards = runtime.restrictions.current
        await open.close()

        // Assert
        #expect(released == .finished)
        #expect(waitingSends == Array(repeating: waitingPrefix + waiting.transaction.rawValue, count: 2))
        #expect(afterwards == .unrestricted)
    }

    /// While the account is locked, `/sync` and a send are answered `401 M_USER_LOCKED` with `soft_logout: true`: the
    /// send parks `accountRestricted`, the account reads locked, and the one refused `/sync` backs off for the
    /// maintenance profile's first delay. Once `/sync` is answered again and that delay passes on the scene's clock, the
    /// lock is proven lifted: the watch signals it and the parked send is reopened at once and sent with its original
    /// transaction ID, two requests to one path in all, without the user retrying.
    @Test func lockedSendResumesWhenSyncSucceedsAgain() async throws {
        // Arrange
        let clock = SceneClock()
        let open = try await OpenWindow.launch(rooms: 1, time: clock.timeSource, syncJitter: .none) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 401, body: Self.lockedBody)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let sendPrefix = Self.sendPrefix(Self.refusedRoom)
        transport.answer(.put, pathPrefix: sendPrefix, status: 401, body: Self.lockedBody)
        let surface = open.session.surface
        let runtime = try await Self.runtime(open)
        let signals = runtime.restrictions.signals()
        let send = Self.message("held by the lock", in: Self.refusedRoom)
        _ = try await surface.sends.submit(send, origin: .ui)
        let parked = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { $0 == .parked(.accountRestricted) }
        let whileLocked = runtime.restrictions.current
        await clock.waitForSleeper(ahead: Self.lockedBackoff)
        let lockedSyncs = transport.count(.get, Self.syncPath)

        // Act
        transport.answer(.put, pathPrefix: sendPrefix, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"lifted"}"#)
        clock.advance(by: Self.lockedBackoff)
        let lifted = await Self.first(of: signals) { $0 == .lifted(open.account.key) }
        let sent = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { $0 == .finished }
        let sends = transport.paths(.put, prefix: sendPrefix)
        let afterwards = runtime.restrictions.current
        await open.close()

        // Assert
        #expect(parked == .parked(.accountRestricted))
        #expect(whileLocked == .restricted(.locked))
        #expect(lockedSyncs == 1)
        #expect(lifted == .lifted(open.account.key))
        #expect(sent == .finished)
        #expect(sends == Array(repeating: sendPrefix + send.transaction.rawValue, count: 2))
        #expect(afterwards == .unrestricted)
    }

    /// A lock (`401 M_USER_LOCKED`, `soft_logout: true`) on `/sync` and on a send keeps the session, as the spec asks:
    /// the account stays `active` rather than soft logged out or retired, its device keys stay the same, every later
    /// request carries the same access token, and sync resumes from the server's answer once the lock lifts and the
    /// refused `/sync`'s backoff passes on the scene's clock.
    @Test func lockedAccountKeepsItsSessionAndKeys() async throws {
        // Arrange
        let clock = SceneClock()
        let open = try await OpenWindow.launch(rooms: 1, time: clock.timeSource, syncJitter: .none) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 401, body: Self.lockedBody)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let key = open.account.key
        let keysBefore = try await Self.deviceKeys(open)
        transport.answer(.put, pathPrefix: Self.sendPrefix(Self.refusedRoom), status: 401, body: Self.lockedBody)
        let surface = open.session.surface
        let send = Self.message("locked", in: Self.refusedRoom)
        _ = try await surface.sends.submit(send, origin: .ui)
        _ = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface) { $0 == .parked(.accountRestricted) }
        await clock.waitForSleeper(ahead: Self.lockedBackoff)
        let lockedSyncs = transport.count(.get, Self.syncPath)
        let process = try #require(open.composition.process)

        // Act
        transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"after-the-lock"}"#)
        clock.advance(by: Self.lockedBackoff)
        let position = await CommitWait.until(feed: surface.feed) { () async -> String? in
            let token = try? await open.scene.read(key) { snapshot throws(StoreFailure) -> String? in
                guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
                    return nil
                }
                return token.rawValue
            }
            return token.flatMap { $0 == "after-the-lock" ? $0 : nil }
        }
        let stage = try await process.registry.account(key)
        let keysAfter = try await Self.deviceKeys(open)
        let syncs = transport.requests(.get, Self.syncPath)
        await open.close()

        // Assert
        guard case .found(let row) = stage else {
            Issue.record("the account's registry row is gone")
            return
        }
        #expect(row.stage == .active)
        #expect(lockedSyncs == 1)
        #expect(position == "after-the-lock")
        #expect(keysAfter == keysBefore)
        #expect(syncs.count > lockedSyncs)
        #expect(syncs.allSatisfy { $0.authorization == .bearer(AppScene.accessToken) })
    }

    /// Deleting another device while the account is suspended (`403 M_USER_SUSPENDED` on `POST /delete_devices`) ends
    /// the settings sheet's run with the restriction, never leaving it running for a password prompt that no
    /// restriction ever shows (A10).
    @Test func suspendedAccountOperationEndsParkedNotRunning() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(.post, "/_matrix/client/v3/delete_devices", status: 403, body: Self.suspendedBody)
        let parts = try DepartureParts(open)
        let sheet = LateSheet()

        // Act
        let ended = await parts.operations.run(DeleteDevicesOperation(devices: [try DeviceId("OLDLAPTOP")]), responder: sheet)
        let requests = open.scene.transport.count(.post, "/_matrix/client/v3/delete_devices")
        await open.close()

        // Assert
        #expect(ended == .ended(.parked(.accountRestricted)))
        #expect(requests == 1)
    }

    /// The path every send of a text message into `room` starts with, before its transaction ID.
    static func sendPrefix(_ room: RoomId) -> String {
        "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/"
    }

    /// A text message `body` into `room`, as the composer submits it.
    static func message(_ body: String, in room: RoomId) -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try! EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }

    /// The queue state of the outgoing item `transaction` of `room` once `accept` holds for it, read at every commit of
    /// the surface's feed; the suite's time limit bounds the wait.
    static func queue(
        of transaction: TransactionId, in room: RoomId, surface: AccountSurface, until accept: @escaping @Sendable (OutgoingQueueState) -> Bool
    ) async -> OutgoingQueueState? {
        let echoes = surface.echoes
        return await CommitWait.until(feed: surface.feed) { () async -> OutgoingQueueState? in
            guard let item = try? await echoes.echoes(in: room).first(where: { $0.transaction == transaction }), accept(item.queue) else {
                return nil
            }
            return item.queue
        }
    }

    /// The first signal of `signals` that `accept` takes; the suite's time limit bounds the wait.
    static func first(
        of signals: AsyncStream<AccountRestrictionSignal>, where accept: (AccountRestrictionSignal) -> Bool
    ) async -> AccountRestrictionSignal? {
        for await signal in signals where accept(signal) {
            return signal
        }
        return nil
    }

    /// The runtime that owns the window's account.
    static func runtime(_ open: OpenWindow) async throws -> AccountRuntime {
        let coordinator = try #require(open.composition.process?.runtime.coordinator)
        return try #require(await coordinator.runtime(of: open.account.key))
    }

    /// The signed device keys of the account's Olm account.
    static func deviceKeys(_ open: OpenWindow) async throws -> [UInt8] {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> [UInt8] in
            guard case .found(let account) = try OlmAccountStore.account(in: snapshot) else {
                return []
            }
            return account.deviceKeys
        }
    }
}
