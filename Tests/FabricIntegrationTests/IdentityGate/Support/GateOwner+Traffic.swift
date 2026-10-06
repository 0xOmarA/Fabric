import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Synchronization

/// The owner's traffic: a test-side `/sync` applied as DC's batch applier will, and encrypted sends played as
/// DC's room-send kind does (decision, `prepareShares` until ready, `encrypt`, the mirror, the `PUT`).
extension GateOwner {
    /// Syncs once with `timeout=0` and applies to-device events, key metadata and each joined room's state with
    /// its membership changes in one transaction.
    @discardableResult
    func sync(position: GateSyncPosition, clock: ObservedHomeserverClock, sender: any RequestSender) async throws -> [UInt8] {
        let since = position.current
        let issuedAt = try CommitSeq(try await read { txn throws(StoreFailure) in try txn.query(CommitProbe.current, NoBindings()).first ?? 0 })
        let received = try await sender.send(
            Sync(since: since, serverTimeout: .zero, profile: .standard), scope: own.scope,
            options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .memory(let bytes) = received.value.body else {
            throw E2EEDeviceError.spilledSync
        }
        if case .known(let date) = received.serverDate {
            clock.observe(date)
        }
        let root = try JSONDocument.parse(bytes).root
        let head = try SyncHead(json: root)
        let rooms = try JoinedRooms.read(root, initial: since == nil)
        let context = IngestContext(
            continuity: since.map { .incremental(since: $0) } ?? .initial(previous: nil), nextBatch: head.nextBatch,
            issuedAtCommit: issuedAt, serverTime: received.serverDate, toDeviceCount: head.toDevice.count)
        let ingest = self.ingest
        let user = own.user
        let kind: SyncBatchKind = since == nil ? .skeleton(.initialLogin) : .incremental(.unobserved)
        try await write { txn throws(StoreFailure) in
            _ = try ingest.applyToDevice(head.toDevice, context: context, in: &txn)
            try ingest.applyKeyMetadata(head.keyMetadata, context: context, in: &txn)
            for room in rooms {
                let outcome = try RoomStateIngest(account: user).apply(room.delta, from: .stream(kind), in: &txn)
                try ingest.applyMembershipChanges(
                    MembershipChanges(
                        encryption: JoinedRooms.knowledge(outcome.encryption.after),
                        transitions: outcome.memberChanges.map(JoinedRooms.transition), timeline: room.timeline),
                    room: room.delta.room, in: &txn)
            }
        }
        position.advance(to: head.nextBatch)
        return bytes
    }

    /// Prepares the shares of send `send` until they are ready, running the engine for its dependencies;
    /// returns the prepared session.
    func prepare(_ room: RoomId, send: IntentID, engine: IntentEngine) async throws -> OutboundSessionRef {
        let service = self.service
        let subscription = feed.subscribeToEveryCommit()
        while true {
            try Task.checkCancellation()
            let preparation = try await write { txn throws(StoreFailure) in
                try service.prepareShares(room: room, purpose: .roomEvent, send: send, in: &txn)
            }
            switch preparation {
            case .ready(let session, let dependencies, _):
                for dependency in dependencies {
                    let settled = await engine.handle(for: dependency).outcome()
                    guard settled == .succeeded || settled == .removed else {
                        throw GateDeviceError.notSent("a share ended \(settled)")
                    }
                }
                return session
            case .waiting(_, let recheck):
                await Self.nextIntentCommit(subscription, recheck: recheck)
            case .blocked(let block):
                throw GateDeviceError.notSent("blocked: \(block)")
            case .notEncrypted(let decision):
                throw GateDeviceError.notSent("not encrypted: \(decision)")
            }
        }
    }

    /// Encrypts `content` with `session` in one transaction; `nil` when the session was replaced.
    func encrypt(_ content: OutgoingContent, in room: RoomId, with session: OutboundSessionRef) async throws -> EncryptedContent? {
        let service = self.service
        return try await write { txn throws(StoreFailure) -> EncryptedContent? in
            do throws(EncryptFailure) {
                return try service.encrypt(room: room, purpose: .roomEvent, content: content, prepared: session, in: &txn)
            } catch {
                switch error {
                case .sessionReplaced: return nil
                case .store(let failure): throw failure
                }
            }
        }
    }

    /// Waits for the mirror to hold the ciphertext's watermark, then `PUT`s it; returns the event ID.
    func transmit(_ encrypted: EncryptedContent, to room: RoomId, sender: any RequestSender) async throws -> EventId {
        let wait = await mirror.ensure(atLeast: encrypted.watermark)
        guard case .mirrored = wait else {
            throw GateDeviceError.notSent("the mirror ended")
        }
        let received = try await sender.send(
            RoomEventPut(room: room, eventType: encrypted.eventType, transaction: TransactionId.generate(), content: encrypted.content),
            scope: own.scope, options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .string(let id) = received.value["event_id"] ?? .null else {
            throw GateDeviceError.notSent("no event ID")
        }
        return try EventId(id)
    }

    /// Sends `text` to `room` encrypted, re-preparing whenever the prepared session was replaced.
    @discardableResult
    func send(_ text: String, to room: RoomId, sender: any RequestSender) async throws -> GateSent {
        let content = try OutgoingContent.text(text)
        let send = IntentID.random()
        return try await withEngine { engine in
            while true {
                let session = try await self.prepare(room, send: send, engine: engine)
                guard let encrypted = try await self.encrypt(content, in: room, with: session) else {
                    continue
                }
                let event = try await self.transmit(encrypted, to: room, sender: sender)
                return GateSent(event: event, session: encrypted.session.sessionId.rawValue, index: encrypted.index)
            }
        }
    }

    /// Returns after the next commit an intent made, or once `recheck`'s time has passed (a bound on the
    /// recheck, as DC's send kind has, not a synchronisation).
    private static func nextIntentCommit(_ subscription: ChangeSubscription, recheck: ShareRecheck) async {
        let limit: Duration =
            switch recheck {
            case .onStoreChange: .seconds(30)
            case .onStoreChangeOrAfter(let duration): duration
            }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in subscription.wakeups {
                    let records = subscription.drain()
                    if records.contains(where: { if case .intent = $0.origin { true } else { false } }) {
                        return
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
            }
            _ = await group.next()
            group.cancelAll()
        }
    }
}

/// One encrypted event that went out.
struct GateSent: Sendable, Equatable {
    /// Its event ID.
    let event: EventId
    /// The session that encrypted it.
    let session: String
    /// Its message index.
    let index: UInt32
}

/// A device's `/sync` position, kept across owners.
struct GateSyncPosition: Sendable {
    /// The device that keeps it.
    let device: GateDevice

    /// The position now.
    var current: SyncToken? { device.position.withLock { $0 } }

    /// Moves it to `token`.
    func advance(to token: SyncToken) {
        device.position.withLock { $0 = token }
    }
}
