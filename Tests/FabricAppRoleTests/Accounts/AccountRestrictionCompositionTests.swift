import AppKit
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
import FabricTestTime
import Testing

/// A locked or suspended account in the production app (client-server API "Account locking" and "Account
/// suspension"; EI 1.11; backbone 4.3, 5.1; CR-W0-17): the window's account surface submits work as the window does,
/// the composed runtime's coordinator classifies the scripted wire's answers (the spec's bodies, `M_USER_LOCKED` as a
/// 401 with `soft_logout: true`, `M_USER_SUSPENDED` as a 403), and the owner's engine, sync loop and restriction release
/// act on them. Weaker oracle: the answers are scripted as a spec-following server sends them; tuwunel cannot lock or
/// suspend an account through its client API.
@MainActor
@Suite(.serialized, .scratchDirectory)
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
    /// How often the owner probes a suspension with the oldest restricted park: the maintenance profile's cap, an hour
    /// (CR-W0-17).
    static let probeInterval = RetryProfile.maintenance.cap
    /// The label of the release loop's sleep until its next probe (`RestrictionReleaseLoop`'s deadline wait).
    static let releaseDeadline = "loop.\(RestrictionReleaseLoop.name.rawValue).deadline"
    /// The path of an upload the server allocates the media ID for (`POST`).
    static let directUploadPath = "/_matrix/media/v3/upload"
    /// The path every upload to a created media ID starts with (`PUT`), before its server name and media ID.
    static let createdUploadPrefix = "/_matrix/media/v3/upload/"
    /// The answer to the attachment's media ID creation and to its upload once the server takes it.
    static let uploadedBody = #"{"content_uri":"mxc://fabric.test/upload1"}"#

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
        _ = try await open.scene.settled(throwing: { try await surface.sends.submit(send, origin: .ui) })
        _ = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        let redaction = RedactCommand(room: Self.otherRoom, target: .event(target), reason: .none, transaction: .generate())

        // Act
        let command = try Command(redaction, lane: .serial(.room(Self.otherRoom)), origin: .ui)
        _ = try await open.scene.settled(throwing: { try await surface.commands.submit(command) })
        let redacted = await Self.queue(of: redaction.transaction, in: Self.otherRoom, surface: surface, scene: open.scene) { $0 == .finished }
        let parked = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { _ in true }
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
        let receipt = try await open.scene.settled(throwing: { try await surface.sends.submit(send, origin: .ui) })
        let parked = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        let whileSuspended = runtime.restrictions.current
        transport.answer(.put, pathPrefix: sendPrefix, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        let reopened = try await open.scene.settled(throwing: {
            try await surface.owner.write { txn throws(StoreFailure) in try control.reopen(IntentID(receipt.id), in: &txn) }
        })
        let sent = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .finished }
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
        let receipt = try await open.scene.settled(throwing: { try await surface.sends.submit(retried, origin: .ui) })
        _ = try await open.scene.settled(throwing: { try await surface.sends.submit(waiting, origin: .ui) })
        _ = await Self.queue(of: retried.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        _ = await Self.queue(of: waiting.transaction, in: Self.otherRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        transport.answer(.put, pathPrefix: retriedPrefix, status: 200, body: #"{"event_id":"$retried:fabric.test"}"#)
        transport.answer(.put, pathPrefix: waitingPrefix, status: 200, body: #"{"event_id":"$waited:fabric.test"}"#)
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        _ = try await open.scene.settled(throwing: {
            try await surface.owner.write { txn throws(StoreFailure) in try control.reopen(IntentID(receipt.id), in: &txn) }
        })
        let released = await Self.queue(of: waiting.transaction, in: Self.otherRoom, surface: surface, scene: open.scene) { $0 == .finished }
        let waitingSends = transport.paths(.put, prefix: waitingPrefix)
        let afterwards = runtime.restrictions.current
        await open.close()

        // Assert
        #expect(released == .finished)
        #expect(waitingSends == Array(repeating: waitingPrefix + waiting.transaction.rawValue, count: 2))
        #expect(afterwards == .unrestricted)
    }

    /// An attachment's upload refused with `403 M_USER_SUSPENDED` parks its send and marks the account suspended by
    /// itself, before anything else was refused; a text in another room is refused and parks too. After the server
    /// lifts the suspension, the window's Try Again of the attachment (`RetryOutgoingCommand`) uploads it again: that
    /// answer of the refused upload proves the lift, so the other room's parked send is released at once and sent with
    /// its original transaction ID, without the owner's hourly probe (CR-W0-18).
    @Test func suspendedUploadMarksTheAccountRestrictedAndItsRetryReleasesTheOtherParkedSend() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let created = Self.uploadedBody
        transport.answer(.post, "/_matrix/media/v1/create", status: 200, body: created)
        transport.answer(.post, Self.directUploadPath, status: 403, body: Self.suspendedBody)
        transport.answer(.put, pathPrefix: Self.createdUploadPrefix, status: 403, body: Self.suspendedBody)
        let waitingPrefix = Self.sendPrefix(Self.otherRoom)
        transport.answer(.put, pathPrefix: waitingPrefix, status: 403, body: Self.suspendedBody)
        let surface = open.session.surface
        let runtime = try await Self.runtime(open)
        let prepared = await open.scene.settled {
            await MediaSends(media: surface.media, sends: surface.sends)
                .send(.bytes(Data("notes".utf8), name: MediaSends.pastedTextName), in: Self.refusedRoom, thread: .main)
        }
        let attachment = try #require(await Self.item(in: Self.refusedRoom, surface: surface, scene: open.scene) { $0.queue == .parked(.accountRestricted) })
        let restrictedByTheUpload = runtime.restrictions.current
        let waiting = Self.message("waiting", in: Self.otherRoom)
        _ = try await open.scene.settled(throwing: { try await surface.sends.submit(waiting, origin: .ui) })
        _ = await Self.queue(of: waiting.transaction, in: Self.otherRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        transport.answer(.post, Self.directUploadPath, status: 200, body: created)
        transport.answer(.put, pathPrefix: Self.createdUploadPrefix, status: 200, body: created)
        transport.answer(.put, pathPrefix: Self.sendPrefix(Self.refusedRoom), status: 200, body: #"{"event_id":"$attachment:fabric.test"}"#)
        transport.answer(.put, pathPrefix: waitingPrefix, status: 200, body: #"{"event_id":"$waited:fabric.test"}"#)
        let retry = RetryOutgoingCommand(room: Self.refusedRoom, item: attachment.transaction)

        // Act
        let command = try Command(retry, lane: .serial(.room(Self.refusedRoom)), origin: .ui)
        _ = try await open.scene.settled(throwing: { try await surface.commands.submit(command) })
        let attachmentSent = await Self.queue(of: attachment.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .finished }
        let afterTheRetry = runtime.restrictions.current
        try #require(afterTheRetry == .unrestricted)
        let released = await Self.queue(of: waiting.transaction, in: Self.otherRoom, surface: surface, scene: open.scene) { $0 == .finished }
        let uploads = transport.paths(.put, prefix: Self.createdUploadPrefix) + transport.paths(.post, prefix: Self.directUploadPath)
        let waitingSends = transport.paths(.put, prefix: waitingPrefix)
        await open.close()

        // Assert
        #expect(prepared == .sent)
        #expect(restrictedByTheUpload == .restricted(.suspended))
        #expect(attachmentSent == .finished)
        #expect(released == .finished)
        #expect(uploads.count == 2)
        #expect(waitingSends == Array(repeating: waitingPrefix + waiting.transaction.rawValue, count: 2))
    }

    /// The owner's rate-limited probe of a suspension, through the production composition: two sends in two rooms are
    /// refused with `403 M_USER_SUSPENDED` and park while the release loop sleeps on the scene's clock. The next launch's
    /// lease start probes with the older send only, which the server refuses again, so it parks again, and the loop
    /// sleeps until its next probe, due an interval after an instant within the relaunch; an advance to a second short
    /// of that deadline sends nothing, and the rest of it brings exactly one more probe, again of the older send. The
    /// clock moves to the loop's own deadline, set as the loop started, not by an interval from where the clock stands,
    /// since the scene's waits since may have let short timers move it. Once the server lifts the suspension, the next
    /// interval's probe goes through: the watch signals the lift, the younger send is released without the user
    /// retrying, and each send went out over its own transaction ID only.
    @Test func suspendedSendsAreProbedAtTheLeaseStartThenHourlyUntilTheServerAnswers() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, time: clock, syncJitter: .none)
        await open.waitUntilOwned()
        _ = await open.scene.waitForSleeper(labelled: Self.releaseDeadline)
        let transport = open.scene.transport
        let olderPrefix = Self.sendPrefix(Self.refusedRoom)
        let youngerPrefix = Self.sendPrefix(Self.otherRoom)
        transport.answer(.put, pathPrefix: olderPrefix, status: 403, body: Self.suspendedBody)
        transport.answer(.put, pathPrefix: youngerPrefix, status: 403, body: Self.suspendedBody)
        let older = Self.message("older", in: Self.refusedRoom)
        let younger = Self.message("younger", in: Self.otherRoom)
        _ = try await open.scene.settled(throwing: { try await open.session.surface.sends.submit(older, origin: .ui) })
        _ = await Self.queue(of: older.transaction, in: Self.refusedRoom, surface: open.session.surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        _ = try await open.scene.settled(throwing: { try await open.session.surface.sends.submit(younger, origin: .ui) })
        _ = await Self.queue(of: younger.transaction, in: Self.otherRoom, surface: open.session.surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        let firstLaunchSends = transport.paths(.put, prefix: olderPrefix) + transport.paths(.put, prefix: youngerPrefix)
        await open.close()
        open.composition.window?.close()
        let relaunchedAt = clock.continuous.now.offset
        let relaunched = try await Self.relaunch(open)
        let surface = relaunched.session.surface
        await transport.waitForRequests(2, .put, prefix: olderPrefix)
        let reparked = await Self.queue(of: older.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        let atLeaseStart = transport.paths(.put, prefix: olderPrefix).count
        await relaunched.waitUntilOwned()
        let runtime = try await Self.runtime(relaunched)
        let signals = runtime.restrictions.signals()
        let whileSuspended = runtime.restrictions.current
        let probeLead = try #require(await open.scene.waitForSleeper(labelled: Self.releaseDeadline))
        let sleeperSeenAt = clock.continuous.now.offset
        let probeArmedAt = sleeperSeenAt + probeLead - Self.probeInterval
        await clock.advance(by: probeLead - .seconds(1))
        let shortOfTheInterval = transport.paths(.put, prefix: olderPrefix).count
        await clock.advance(by: .seconds(1))
        await transport.waitForRequests(3, .put, prefix: olderPrefix)
        _ = await Self.queue(of: older.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        let youngerWhileRefused = transport.paths(.put, prefix: youngerPrefix).count
        transport.answer(.put, pathPrefix: olderPrefix, status: 200, body: #"{"event_id":"$older:fabric.test"}"#)
        transport.answer(.put, pathPrefix: youngerPrefix, status: 200, body: #"{"event_id":"$younger:fabric.test"}"#)

        // Act
        await clock.advance(by: Self.probeInterval)
        let lifted = await Self.first(of: signals, in: open.scene) { [key = open.account.key] in $0 == .lifted(key) }
        let olderSent = await Self.queue(of: older.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .finished }
        let youngerSent = await Self.queue(of: younger.transaction, in: Self.otherRoom, surface: surface, scene: open.scene) { $0 == .finished }
        let olderSends = transport.paths(.put, prefix: olderPrefix)
        let youngerSends = transport.paths(.put, prefix: youngerPrefix)
        let afterwards = runtime.restrictions.current
        await relaunched.close()

        // Assert
        let olderPath = olderPrefix + older.transaction.rawValue
        let youngerPath = youngerPrefix + younger.transaction.rawValue
        #expect(firstLaunchSends == [olderPath, youngerPath])
        #expect(reparked == .parked(.accountRestricted))
        #expect(atLeaseStart == 2)
        #expect(whileSuspended == .restricted(.suspended))
        #expect(probeArmedAt >= relaunchedAt)
        #expect(probeArmedAt <= sleeperSeenAt)
        #expect(shortOfTheInterval == 2)
        #expect(youngerWhileRefused == 1)
        #expect(lifted == .lifted(open.account.key))
        #expect(olderSent == .finished)
        #expect(youngerSent == .finished)
        #expect(olderSends == Array(repeating: olderPath, count: 4))
        #expect(youngerSends == Array(repeating: youngerPath, count: 2))
        #expect(afterwards == .unrestricted)
    }

    /// While the account is locked, `/sync` and a send are answered `401 M_USER_LOCKED` with `soft_logout: true`: the
    /// send parks `accountRestricted`, the account reads locked, and the one refused `/sync` backs off for the
    /// maintenance profile's first delay. Once `/sync` is answered again and that delay passes on the scene's clock, the
    /// lock is proven lifted: the watch signals it and the parked send is reopened at once and sent with its original
    /// transaction ID, two requests to one path in all, without the user retrying.
    @Test func lockedSendResumesWhenSyncSucceedsAgain() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 401, body: Self.lockedBody)
            Self.refuseTheOwnersStartAsLocked(on: scene.transport)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let sendPrefix = Self.sendPrefix(Self.refusedRoom)
        transport.answer(.put, pathPrefix: sendPrefix, status: 401, body: Self.lockedBody)
        let surface = open.session.surface
        let runtime = try await Self.runtime(open)
        let signals = runtime.restrictions.signals()
        let send = Self.message("held by the lock", in: Self.refusedRoom)
        _ = try await open.scene.settled(throwing: { try await surface.sends.submit(send, origin: .ui) })
        let parked = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        let whileLocked = runtime.restrictions.current
        await open.scene.waitForSleeper(ahead: Self.lockedBackoff)
        let lockedSyncs = transport.count(.get, Self.syncPath)

        // Act
        transport.answer(.put, pathPrefix: sendPrefix, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"lifted"}"#)
        Self.acceptTheOwnersStart(on: transport)
        await clock.advance(by: Self.lockedBackoff)
        let lifted = await Self.first(of: signals, in: open.scene) { [key = open.account.key] in $0 == .lifted(key) }
        let sent = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .finished }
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
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 401, body: Self.lockedBody)
            Self.refuseTheOwnersStartAsLocked(on: scene.transport)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let key = open.account.key
        let keysBefore = try await Self.deviceKeys(open)
        transport.answer(.put, pathPrefix: Self.sendPrefix(Self.refusedRoom), status: 401, body: Self.lockedBody)
        let surface = open.session.surface
        let send = Self.message("locked", in: Self.refusedRoom)
        _ = try await open.scene.settled(throwing: { try await surface.sends.submit(send, origin: .ui) })
        _ = await Self.queue(of: send.transaction, in: Self.refusedRoom, surface: surface, scene: open.scene) { $0 == .parked(.accountRestricted) }
        await open.scene.waitForSleeper(ahead: Self.lockedBackoff)
        let lockedSyncs = transport.count(.get, Self.syncPath)
        let process = try #require(open.composition.process)

        // Act
        transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"after-the-lock"}"#)
        Self.acceptTheOwnersStart(on: transport)
        await clock.advance(by: Self.lockedBackoff)
        let position = await open.scene.committed(feed: surface.feed) { () async -> String? in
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
        open.scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        let parts = try DepartureParts(open)
        let sheet = LateSheet()

        // Act
        let operation = DeleteDevicesOperation(devices: [try DeviceId("OLDLAPTOP")])
        let ended = await open.scene.settled { await parts.operations.run(operation, responder: sheet) }
        let requests = open.scene.transport.count(.post, "/_matrix/client/v3/delete_devices")
        await open.close()

        // Assert
        #expect(ended == .ended(.parked(.accountRestricted)))
        #expect(requests == 1)
    }

    /// Answers the owner's first outbound requests as a locked account's server answers them, `401 M_USER_LOCKED`
    /// (`body`): its rollback marker and its key upload, which the scene's server otherwise takes. A server that locked
    /// the account refuses every authenticated request, so no answer of the owner's start reads as the lock lifted.
    static func refuseTheOwnersStartAsLocked(on transport: HeldTransport, body: String = lockedBody) {
        refuseTheOwnersStart(on: transport, status: 401, body: body)
    }

    /// Answers the owner's first outbound requests (its rollback marker and its key upload) with `status` and `body`.
    static func refuseTheOwnersStart(on transport: HeldTransport, status: Int, body: String) {
        transport.answer(.get, pathPrefix: AppScene.rollbackMarkerPrefix, status: status, body: body)
        transport.answer(.put, pathPrefix: AppScene.rollbackMarkerPrefix, status: status, body: body)
        transport.answer(.post, "/_matrix/client/v3/keys/upload", status: status, body: body)
    }

    /// Answers the owner's first outbound requests again as the scene's server does once the server lifted the lock: the
    /// rollback marker kept as account data (a read answers the last write the server took) and the key upload taken.
    static func acceptTheOwnersStart(on transport: HeldTransport) {
        AppScene.backgroundAnswers.filter { answer in
            [HTTPMethod.get, .put].contains(answer.method) && answer.covers(AppScene.rollbackMarkerPrefix)
                || answer.method == .post && answer.covers("/_matrix/client/v3/keys/upload")
        }.forEach { $0.script(on: transport) }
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
    /// the surface's feed and at rest; `nil` when `scene` comes to rest first, which fails the test there.
    static func queue(
        of transaction: TransactionId, in room: RoomId, surface: AccountSurface, scene: AppScene,
        until accept: @escaping @Sendable (OutgoingQueueState) -> Bool
    ) async -> OutgoingQueueState? {
        let echoes = surface.echoes
        return await scene.committed(feed: surface.feed) { () async -> OutgoingQueueState? in
            guard let item = try? await echoes.echoes(in: room).first(where: { $0.transaction == transaction }), accept(item.queue) else {
                return nil
            }
            return item.queue
        }
    }

    /// The first outgoing item of `room` that `accept` takes, read at every commit of the surface's feed and at rest;
    /// `nil` when `scene` comes to rest first, which fails the test there.
    static func item(
        in room: RoomId, surface: AccountSurface, scene: AppScene, where accept: @escaping @Sendable (OutgoingItem) -> Bool
    ) async -> OutgoingItem? {
        let echoes = surface.echoes
        return await scene.committed(feed: surface.feed) { () async -> OutgoingItem? in
            try? await echoes.echoes(in: room).first(where: accept)
        }
    }

    /// The first signal of `signals` that `accept` takes, read by a tracked task of `scene` while the scene settles;
    /// `nil` when the scene comes to rest first, which fails the test there.
    static func first(
        of signals: TrackedStream<AccountRestrictionSignal>, in scene: AppScene, where accept: @escaping @Sendable (AccountRestrictionSignal) -> Bool
    ) async -> AccountRestrictionSignal? {
        await scene.settled { () async -> AccountRestrictionSignal? in
            for await signal in signals where accept(signal) {
                return signal
            }
            return nil
        }
    }

    /// The window of a second launch of `open`'s scene, after `open` quit, once the runtime started; its account and
    /// rooms are `open`'s.
    static func relaunch(_ open: OpenWindow) async throws -> OpenWindow {
        let milestones = RecordedMilestones()
        let composition = open.scene.composition(recording: milestones)
        let run = open.scene.launch(composition)
        await open.scene.settle { milestones.index(of: "firstFrame") != nil }
        await open.scene.settle { milestones.index(of: "runtimeStarted") != nil }
        return OpenWindow(scene: open.scene, composition: composition, run: run, account: open.account, rooms: open.rooms)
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
