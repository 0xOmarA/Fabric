import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The steps of DC's room send (W7.1, DC 12.4) that surround the encryption service, played by the test while
/// the intent engine runs the E2EE intents: the decision, `prepareShares` again on every intent commit or when
/// its bound expires, a wait for every dependency it returned, `encrypt` (back to `prepareShares` on
/// `sessionReplaced`), and the room-event `PUT` with the committed ciphertext through the device's sender.
///
/// A send runs as a tracked task of the device's clocks, as DC's send kind runs in the engine, so the scenario's
/// `settle()` returns only once it reached a wait; the bound of a waiting preparation is a sleep on the device's manual
/// continuous clock, which only the test moves.
struct SendDriver: Sendable {
    /// The device.
    let device: EncryptionDevice
    /// The running engine.
    let engine: IntentEngine
    /// Every wait `prepareShares` answered, oldest first.
    let waits = ShareWaitLog()

    /// Sends `content` to `room` as one send intent `send`, and returns what went out or why nothing did.
    func send(
        _ content: OutgoingContent, to room: RoomId, purpose: SendPurpose = .roomEvent, send: IntentID = IntentID.random()
    ) async throws -> SendResult {
        try await start(content, to: room, purpose: purpose, send: send).value
    }

    /// Starts the send of `content` as a tracked task of the device's clocks and returns the task.
    func start(
        _ content: OutgoingContent, to room: RoomId, purpose: SendPurpose = .roomEvent, send: IntentID = IntentID.random()
    ) -> Task<SendResult, any Error> {
        device.time.activity.throwingRoot("test.sendDriver") { [self] in
            try await run(content, to: room, purpose: purpose, send: send)
        }
    }

    /// The send itself: the decision, the preparation and the transmit.
    private func run(_ content: OutgoingContent, to room: RoomId, purpose: SendPurpose, send: IntentID) async throws -> SendResult {
        let service = device.service
        let decision = try await device.store.read { txn throws(StoreFailure) in
            try service.decide(room: room, eventType: content.eventType, in: txn)
        }
        switch decision {
        case .encrypt:
            break
        case .plaintext, .serverReadable:
            return .plaintext(try await put(eventType: content.eventType, content: .object(content.content), to: room))
        case .awaitState, .refuse:
            return .undecided(decision)
        }
        while true {
            switch try await prepare(room, purpose: purpose, send: send) {
            case .ready(let session, let outcome):
                guard case .sent(let event) = try await transmit(content, to: room, purpose: purpose, with: session, outcome: outcome) else {
                    continue
                }
                return .sent(event)
            case .blocked(let block):
                return .blocked(block)
            case .notEncrypted(let decision):
                return .undecided(decision)
            }
        }
    }

    /// Prepares the shares of send `send` until they are ready (every dependency succeeded), blocked or no
    /// longer encrypted, re-running `prepareShares` on every intent commit or when its bound expires.
    func prepare(_ room: RoomId, purpose: SendPurpose = .roomEvent, send: IntentID) async throws -> PreparedSend {
        let service = device.service
        let subscription = device.store.feed.subscribeToEveryCommit()
        while true {
            let preparation = try await device.store.write { txn throws(StoreFailure) in
                try service.prepareShares(room: room, purpose: purpose, send: send, in: &txn)
            }
            switch preparation {
            case .ready(let session, let dependencies, let outcome):
                for dependency in dependencies {
                    let settled = await engine.handle(for: dependency).outcome()
                    guard settled == .succeeded || settled == .removed else {
                        throw SendDriverError.dependencyEnded(settled)
                    }
                }
                return .ready(session: session, outcome: outcome)
            case .waiting(let wait, let recheck):
                waits.record(ShareWaitEntry(wait: wait, recheck: recheck))
                await nextIntentCommit(subscription, recheck: recheck)
            case .blocked(let block):
                return .blocked(block)
            case .notEncrypted(let decision):
                return .notEncrypted(decision)
            case .failed(let failure):
                throw SendDriverError.notSent("the shares could not be prepared: \(failure)")
            }
        }
    }

    /// Encrypts `content` with the prepared `session` and sends it, or reports that the session was replaced.
    func transmit(
        _ content: OutgoingContent, to room: RoomId, purpose: SendPurpose = .roomEvent, with session: OutboundSessionRef,
        outcome: PolicyOutcome
    ) async throws -> TransmitResult {
        guard case .encrypted(let encrypted) = try await encrypt(content, in: room, purpose: purpose, with: session) else {
            return .sessionReplaced
        }
        let event = try await put(eventType: encrypted.eventType, content: encrypted.content, to: room)
        return .sent(SentEvent(event: event, encrypted: encrypted, outcome: outcome))
    }

    /// `encrypt` in one transaction, its typed failure as a value.
    private func encrypt(_ content: OutgoingContent, in room: RoomId, purpose: SendPurpose, with session: OutboundSessionRef)
        async throws -> DriverEncrypt
    {
        let service = device.service
        return try await device.store.write { txn throws(StoreFailure) in
            do throws(EncryptFailure) {
                return .encrypted(try service.encrypt(room: room, purpose: purpose, content: content, prepared: session, in: &txn))
            } catch {
                switch error {
                case .sessionReplaced: return .sessionReplaced
                case .store(let failure): throw failure
                }
            }
        }
    }

    /// `PUT /rooms/{room}/send/{type}/{txnId}` through the device's sender; returns the event ID.
    private func put(eventType: EventType, content: JSONValue, to room: RoomId) async throws -> EventId {
        let received = try await device.sender.send(
            RoomEventPut(room: room, eventType: eventType, transaction: TransactionId.generate(), content: content), scope: device.own.scope,
            options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .string(let id) = received.value["event_id"] ?? .null else {
            throw SendDriverError.notSent("the server answered without an event ID")
        }
        return try EventId(id)
    }

    /// Returns after the next commit an intent made, or, for a bounded wait, once `recheck`'s time has passed on the
    /// device's continuous clock; both waits are tracked children of the caller.
    private func nextIntentCommit(_ subscription: ChangeSubscription, recheck: ShareRecheck) async {
        let time = device.time.timeSource
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("test.sendDriver.commits") {
                for await _ in subscription.wakeups {
                    let records = subscription.drain()
                    if records.contains(where: { if case .intent = $0.origin { true } else { false } }) {
                        return
                    }
                }
            }
            if case .onStoreChangeOrAfter(let limit) = recheck {
                group.addTask("test.sendDriver.recheck") {
                    try? await OpenedClock.continuous(of: time).sleep(for: limit)
                }
            }
            _ = await group.next()
            group.cancelAll()
        }
    }
}

/// The waits a driver's preparations answered, in order.
final class ShareWaitLog: Sendable {
    /// The entries.
    private let entries = Mutex<[ShareWaitEntry]>([])

    /// An empty log.
    init() {}

    /// Every wait so far, oldest first.
    var all: [ShareWaitEntry] {
        entries.withLock { $0 }
    }

    /// Appends `entry`.
    func record(_ entry: ShareWaitEntry) {
        entries.withLock { $0.append(entry) }
    }
}

/// One `.waiting` answer of `prepareShares`.
struct ShareWaitEntry: Sendable, Equatable {
    /// What the shares waited for.
    let wait: ShareWait
    /// When the driver prepared again.
    let recheck: ShareRecheck
}

/// What a driven send did.
enum SendResult: Sendable {
    /// Encrypted and sent.
    case sent(SentEvent)
    /// Sent in clear: the decision chose plaintext.
    case plaintext(EventId)
    /// The trust policy blocks it.
    case blocked(PolicyBlock)
    /// The decision did not allow a send.
    case undecided(EncryptionDecision)

    /// The sent event, or a failure naming what happened instead.
    func sent() throws -> SentEvent {
        guard case .sent(let event) = self else {
            throw SendDriverError.notSent(String(describing: self))
        }
        return event
    }
}

/// What a preparation ended with.
enum PreparedSend: Sendable {
    /// Ready, with every dependency succeeded.
    case ready(session: OutboundSessionRef, outcome: PolicyOutcome)
    /// Blocked by the policy.
    case blocked(PolicyBlock)
    /// The decision no longer encrypts.
    case notEncrypted(EncryptionDecision)
}

/// What one encrypt-and-send did.
enum TransmitResult: Sendable {
    /// Sent.
    case sent(SentEvent)
    /// The prepared session was replaced; nothing was sent.
    case sessionReplaced
}

/// One encrypted event that went out.
struct SentEvent: Sendable {
    /// Its event ID.
    let event: EventId
    /// Its ciphertext.
    let encrypted: EncryptedContent
    /// The policy outcome stored with it.
    let outcome: PolicyOutcome
}

/// What one encrypt attempt did.
private enum DriverEncrypt: Sendable {
    /// The ciphertext.
    case encrypted(EncryptedContent)
    /// The prepared session was replaced.
    case sessionReplaced
}

/// Why the driver stopped.
enum SendDriverError: Error {
    /// A dependency ended without succeeding.
    case dependencyEnded(IntentOutcome)
    /// The send did not go out encrypted.
    case notSent(String)
}

/// `PUT /rooms/{roomId}/send/{eventType}/{txnId}` with committed content, as DC's transmit step sends it.
struct RoomEventPut: SpecEndpoint, Equatable {
    /// `{"event_id": ...}`.
    typealias Response = JSONObject
    /// `sendMessage`.
    static let operation = OperationID.sendMessage
    /// `PUT`.
    static let method = FabricAPI.HTTPMethod.put
    /// Needs the access token.
    static let auth = AuthRequirement.accessToken
    /// Deduplicated by transaction ID.
    static let effect = EffectClass.idempotentWrite
    /// Message sends.
    static let rateClass = RateClass.send
    /// `/_matrix/client/v3`.
    static let base = APIBase.clientV3
    /// The spec's path.
    static let pathTemplate = "/rooms/{roomId}/send/{eventType}/{txnId}"

    /// The room.
    let room: RoomId
    /// The event type.
    let eventType: EventType
    /// The transaction ID.
    let transaction: TransactionId
    /// The content.
    let content: JSONValue

    /// `/rooms/{roomId}/send/{eventType}/{txnId}`.
    var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [.literal("rooms"), .parameter(room.rawValue), .literal("send"), .parameter(eventType.rawValue), .parameter(transaction.rawValue)])
    }

    /// No query items.
    var query: [QueryItem] { [] }

    /// The content's compact bytes.
    var body: RequestBody { .json(EncodedJSON(content)) }

    /// The standard deadlines.
    var timeout: TimeoutProfile { .standard }

    /// Decodes the response object.
    static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> JSONObject {
        try ResponseDecoding.decode(JSONObject.self, from: response)
    }
}
