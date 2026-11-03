import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// The homeserver of C10's crash matrix as far as it outlives a process: the account's room events, to-device
/// messages and one-time keys it accepted, kept in a file under the crash world's root, so a kill's clone of the root
/// holds exactly what the server had applied at that instant, as a real server keeps what a dead client sent
/// (docs/TESTING.md "Crash injection"; `CrashSurvivingState.underTheRoot`).
///
/// Every incarnation opens its own `MemoryHomeserver` with these routes over the ledger it finds under the root:
///
/// - `PUT /rooms/{room}/send/{type}/{txnId}` stores the event once per transaction ID and answers its event ID again
///   for a repeated one (what the spec asks and FakeServerModelInteropTests checks against tuwunel);
/// - `PUT /sendToDevice/{type}/{txnId}` queues the messages once per transaction ID;
/// - `POST /keys/upload` stores each one-time key by key ID and skips one it already holds; a key ID that comes again
///   with another key is refused with 400 and counted, since that is broken local state (EI 1.13, T1); it answers the
///   count of the keys the batch reported before the operation plus the new ones;
/// - `POST /keys/query` and `POST /keys/claim` answer what the seed's `ServerModel` answered, so the account learns
///   bob's device and can claim one of his one-time keys.
///
/// Each change is written to the file before the route answers. The boundaries around delivery are `EffectsSender`'s.
final class EffectsServer: Sendable {
    /// The ledger's file name under the root.
    static let fileName = "effects-server.json"

    /// The ledger's file.
    private let file: URL
    /// The ledger as last written.
    private let ledger: Mutex<EffectsLedger>

    /// The server over the ledger under `root`; an empty ledger when the root holds none yet.
    init(root: URL) throws {
        file = root.appending(path: Self.fileName)
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            ledger = Mutex(try JSONDecoder().decode(EffectsLedger.self, from: Data(contentsOf: file)))
        } else {
            ledger = Mutex(EffectsLedger())
        }
    }

    /// What the server holds now.
    var current: EffectsLedger {
        ledger.withLock { $0 }
    }

    /// The routes of an incarnation: the script's `/sync` answers from the positions in `answering`, the key reads,
    /// and the three effect requests over the ledger.
    func routes(script: CryptoEffectsScript, answering: Set<CryptoEffectsScript.Token>) -> [MemoryRoute] {
        let base = "/_matrix/client/v3/"
        return [
            script.route(answering: answering),
            MemoryRoute("keys-query", serving: RequestPattern(.post, base + "keys/query")) { _, _ in
                .answer(.response(Self.json(script.deviceKeys)))
            },
            MemoryRoute("keys-claim", serving: RequestPattern(.post, base + "keys/claim")) { _, _ in
                .answer(.response(Self.json(script.claimedKey)))
            },
            MemoryRoute("keys-upload", serving: RequestPattern(.post, base + "keys/upload")) { [self] request, _ in
                .answer(.response(upload(request)))
            },
            MemoryRoute("send-to-device", serving: RequestPattern(.put, pathPrefix: base + "sendToDevice/")) { [self] request, _ in
                .answer(.response(sendToDevice(request)))
            },
            MemoryRoute("room-send", serving: RequestPattern(.put, pathPrefix: base + "rooms/")) { [self] request, _ in
                .answer(.response(roomSend(request)))
            },
        ]
    }

    /// `PUT /rooms/{room}/send/{type}/{txnId}`.
    private func roomSend(_ request: ServerRequest) -> ServerResponse {
        let segments = request.path.split(separator: "/", omittingEmptySubsequences: true).map { String($0).removingPercentEncoding ?? String($0) }
        guard segments.count == 8, segments[5] == "send", case .parsed(let body) = request.body.json, let content = try? body.root.value() else {
            return ServerResponse.matrixError(status: 400, errcode: "M_UNRECOGNIZED", message: "not a room send")
        }
        let room = segments[4]
        let type = segments[6]
        let transaction = segments[7]
        return change { ledger in
            if let sent = ledger.events.first(where: { $0.transaction == transaction }) {
                return .unchanged(Self.eventAnswer(sent.eventId))
            }
            let event = LedgerEvent(
                transaction: transaction, eventId: "$effects_sent_\(ledger.events.count + 1)", room: room, type: type,
                content: String(decoding: content.encoded(), as: UTF8.self))
            ledger.events.append(event)
            return .changed(Self.eventAnswer(event.eventId))
        }
    }

    /// `PUT /sendToDevice/{type}/{txnId}`.
    private func sendToDevice(_ request: ServerRequest) -> ServerResponse {
        let segments = request.path.split(separator: "/", omittingEmptySubsequences: true).map { String($0).removingPercentEncoding ?? String($0) }
        guard segments.count == 6, case .parsed(let body) = request.body.json, let root = try? body.root.value(),
            let users = root.field("messages")?.objectMembers
        else {
            return ServerResponse.matrixError(status: 400, errcode: "M_UNRECOGNIZED", message: "not a to-device request")
        }
        let type = segments[4]
        let transaction = segments[5]
        let messages = users.flatMap { user in
            (user.value.objectMembers ?? []).map { device in
                LedgerToDevice(
                    transaction: transaction, type: type, user: user.key.rawValue, device: device.key.rawValue,
                    content: String(decoding: device.value.encoded(), as: UTF8.self))
            }
        }
        return change { ledger in
            guard !ledger.toDeviceTransactions.contains(transaction) else {
                return .unchanged(.ok([:]))
            }
            ledger.toDeviceTransactions.append(transaction)
            ledger.toDevice += messages
            return .changed(.ok([:]))
        }
    }

    /// `POST /keys/upload`: one-time keys by ID, a repeated ID with the same key skipped, with another key refused.
    private func upload(_ request: ServerRequest) -> ServerResponse {
        guard case .parsed(let body) = request.body.json, let root = try? body.root.value() else {
            return ServerResponse.matrixError(status: 400, errcode: "M_NOT_JSON", message: "not JSON")
        }
        let keys = (root.field("one_time_keys")?.objectMembers ?? []).map { member in
            UploadedKey(id: member.key.rawValue, key: String(decoding: member.value.encoded(), as: UTF8.self))
        }
        return change { ledger in
            if keys.contains(where: { key in ledger.oneTimeKeys[key.id].map { $0 != key.key } ?? false }) {
                ledger.refusedUploads += 1
                return .changed(ServerResponse.matrixError(status: 400, errcode: "M_INVALID_PARAM", message: "one-time key ID reused with another key"))
            }
            let fresh = keys.filter { ledger.oneTimeKeys[$0.id] == nil }
            for key in fresh {
                ledger.oneTimeKeys[key.id] = key.key
            }
            let count = CryptoEffectsScript.reportedOneTimeKeys + ledger.oneTimeKeys.count
            let answer: ServerResponse = .ok(.members([ModelMember("one_time_key_counts", .members([ModelMember("signed_curve25519", .int(count))]))]))
            return fresh.isEmpty ? .unchanged(answer) : .changed(answer)
        }
    }

    /// Applies `body` to the ledger and, when it changed it, writes the file before answering; a write that fails
    /// keeps the ledger as it was and answers 500, so nothing is applied that the file does not hold.
    private func change(_ body: (inout EffectsLedger) -> LedgerChange) -> ServerResponse {
        ledger.withLock { ledger in
            var next = ledger
            switch body(&next) {
            case .unchanged(let answer):
                return answer
            case .changed(let answer):
                do {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    try encoder.encode(next).write(to: file, options: .atomic)
                } catch {
                    return ServerResponse.matrixError(status: 500, errcode: "M_UNKNOWN", message: "the ledger was not written: \(error)")
                }
                ledger = next
                return answer
            }
        }
    }

    /// `{"event_id": id}`.
    private static func eventAnswer(_ id: String) -> ServerResponse {
        .ok(.members([ModelMember("event_id", .string(id))]))
    }

    /// A 200 carrying `text` as JSON.
    static func json(_ text: String) -> ServerResponse {
        ServerResponse(status: 200, body: .bytes(Array(text.utf8), contentType: "application/json"))
    }
}

/// What a ledger change did, and the answer.
private enum LedgerChange {
    /// Nothing new: a repeated transaction, or keys the server holds.
    case unchanged(ServerResponse)
    /// The ledger changed; the answer is given once the file holds it.
    case changed(ServerResponse)
}

/// One one-time key of an upload.
private struct UploadedKey {
    /// `signed_curve25519:<id>`.
    let id: String
    /// The signed key object as JSON text.
    let key: String
}

/// Everything the effects server applied.
struct EffectsLedger: Codable, Sendable, Equatable {
    /// The account's room events, in the order the server stored them.
    var events: [LedgerEvent] = []
    /// The account's to-device messages, in the order the server queued them.
    var toDevice: [LedgerToDevice] = []
    /// The transaction IDs of the to-device requests applied.
    var toDeviceTransactions: [String] = []
    /// The one-time keys uploaded during the matrix, by key ID: the signed key object as JSON text.
    var oneTimeKeys: [String: String] = [:]
    /// Uploads refused because a key ID came again with another key.
    var refusedUploads = 0
}

/// A room event the account sent.
struct LedgerEvent: Codable, Sendable, Equatable {
    /// The client's transaction ID.
    let transaction: String
    /// The event ID the server gave it.
    let eventId: String
    /// The room ID.
    let room: String
    /// The event type (`m.room.encrypted` for an encrypted send).
    let type: String
    /// The content as JSON text.
    let content: String
}

/// One to-device message the account sent, for one device.
struct LedgerToDevice: Codable, Sendable, Equatable {
    /// The request's transaction ID.
    let transaction: String
    /// The event type.
    let type: String
    /// The recipient user.
    let user: String
    /// The recipient device.
    let device: String
    /// The content as JSON text.
    let content: String
}

/// The sender of C10's owner: the server's own, with the crash boundaries of a request that has an effect at the
/// server (`PUT /sendToDevice`, `POST /keys/upload`, `PUT /rooms/{room}/send`): `net.beforeDeliver` before the server
/// sees it (a kill there leaves nothing at the server) and `net.afterApply` after the server applied it and before the
/// client has the answer (a kill there leaves the effect at the server and the client never knowing). Every other
/// request goes through unchanged.
struct EffectsSender: RequestSender {
    /// The server's sender.
    let base: MemoryHomeserverSender

    /// Sends `endpoint`; an effect request reaches the two boundaries around the server's answer, and a failed
    /// boundary (a killed incarnation) ends the call as cancelled.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard Self.hasEffect(ServerRequest(endpoint, scope: scope)) else {
            return try await base.send(endpoint, scope: scope, options: options)
        }
        guard case .proceed = CrashPoint("net.beforeDeliver").reach() else {
            throw .cancelled
        }
        let received = try await base.send(endpoint, scope: scope, options: options)
        guard case .proceed = CrashPoint("net.afterApply").reach() else {
            throw .cancelled
        }
        return received
    }

    /// Reads have no effect at the server.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await base.read(endpoint, scope: scope, options: options)
    }

    /// Whether `request` changes what the server holds of the account: a to-device request, a key upload or a room
    /// send.
    static func hasEffect(_ request: ServerRequest) -> Bool {
        let base = "/_matrix/client/v3/"
        switch request.method {
        case .put:
            return request.path.hasPrefix(base + "sendToDevice/") || (request.path.hasPrefix(base + "rooms/") && request.path.contains("/send/"))
        case .post:
            return request.path == base + "keys/upload"
        default:
            return false
        }
    }
}

/// Bob's view of what the server holds for him after a case: one `/sync` answering every to-device message the
/// account sent his device and every event it sent to the outbound room, in the order the server stored them, on a
/// server of its own that answers nothing else (bob's fork syncs once, and its counts are the oracle's).
enum BobsInbox {
    /// A server answering bob's first `/sync` with what `ledger` holds for `bob`'s device in `room`.
    static func server(for ledger: EffectsLedger, bob: ModelAccountRef, room: String) -> MemoryHomeserver {
        let toDevice = ledger.toDevice.filter { $0.user == bob.user && ($0.device == bob.device || $0.device == "*") }.map { message in
            #"{"type":"\#(message.type)","sender":"\#(PipelineOwner.me.rawValue)","content":\#(message.content)}"#
        }
        let timeline = ledger.events.filter { $0.room == room }.map { event in
            #"{"event_id":"\#(event.eventId)","type":"\#(event.type)","sender":"\#(PipelineOwner.me.rawValue)","origin_server_ts":\#(CryptoEffectsScript.timestamp),"content":\#(event.content)}"#
        }
        let body =
            #"{"next_batch":"bob_1","to_device":{"events":[\#(toDevice.joined(separator: ","))]},"rooms":{"join":{"\#(room)":{"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false}}}}}"#
        let server = MemoryHomeserver(time: ManualTimeSource())
        server.addRoute(
            MemoryRoute("bob-sync", serving: .sync) { request, _ in
                request.queryValue("since") == nil ? .answer(.response(EffectsServer.json(body))) : .answer(.response(.ok([:])))
            })
        return server
    }
}

/// A device of the model as the script keeps it: its user and device IDs.
struct ModelAccountRef: Sendable, Equatable {
    /// The user ID.
    let user: String
    /// The device ID.
    let device: String
}
