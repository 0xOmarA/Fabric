import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Synchronization

/// A homeserver whose backup holds one room's sessions exactly as given: every `GET /room_keys/keys/{roomId}`
/// answers them, byte for byte, so crafted `session_data` reaches Fabric's restore unchanged; every other
/// request is answered `M_NOT_FOUND`.
final class CannedBackupServer: RequestSender {
    /// The `{"sessions": ...}` body of the room.
    private let body: [UInt8]
    /// The room fetches answered.
    private let fetches = Mutex(0)

    /// A server answering `sessions` for the room fetch.
    init(sessions: JSONObject) {
        body = JSONValue.object(JSONObject(members: [JSONObject.Member(key: "sessions", value: .object(sessions))])).encoded()
    }

    /// How many room fetches were answered.
    var fetchCount: Int { fetches.withLock { $0 } }

    /// Answers the room fetch; refuses everything else.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getRoomKeysByRoomId else {
            throw .rejected(.notFound, status: 404)
        }
        fetches.withLock { $0 += 1 }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
