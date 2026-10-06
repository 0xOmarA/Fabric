package import FabricAPI
package import FabricCore
internal import FabricProtocol

/// The request of one bootstrap chunk (DC 6.5): `GET /_matrix/client/v3/sync` without `since`, filtered to the
/// chunk's rooms, asking the server not to wait.
///
/// It acknowledges nothing (D1): no `since` is sent and the response's `next_batch`, to-device, device-list and global
/// account-data sections are ignored. It is a separate endpoint type from the stream's `Sync` because it belongs to
/// the coordinator's `maintenance` pool (bootstrap chunks yield to the live stream, ES 1.3.5), and so its body never
/// lands in the stream's `staging/spill/sync.json`: the stream and the chunk are two concurrent readers with one fixed
/// spill name each (backbone 2.1), and the job writes its own `bootstrap.json`.
///
/// ```swift
/// let received = try await sender.send(BootstrapSyncRequest(rooms: rooms, attempt: 0), scope: scope, options: options)
/// ```
package struct BootstrapSyncRequest: SpecEndpoint, ReadEndpoint, Equatable {
    /// The body is streamed by the job, not decoded here.
    package typealias Response = RawResponseBody
    /// The operation is `/sync`.
    package static let operation = OperationID.sync
    /// `GET`.
    package static let method = HTTPMethod.get
    /// The access token is required.
    package static let auth = AuthRequirement.accessToken
    /// A read.
    package static let effect = EffectClass.read
    /// Bootstrap chunks belong to the maintenance pool.
    package static let rateClass = RateClass.maintenance
    /// `/_matrix/client/v3`.
    package static let base = APIBase.clientV3
    /// `/sync`.
    package static let pathTemplate = "/sync"

    /// The chunk's rooms.
    package let rooms: [RoomId]
    /// Consecutive first-byte timeouts of chunk requests, which grow the computed deadline.
    package let attempt: Int

    /// The request of a chunk of `rooms`.
    package init(rooms: [RoomId], attempt: Int) {
        self.rooms = rooms
        self.attempt = attempt
    }

    /// `/sync`.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("sync")])
    }

    /// The inline snapshot filter, `timeout=0`, `set_presence=offline` (a bootstrap never makes the user look
    /// online) and `use_state_after=true`.
    package var query: [QueryItem] {
        [
            QueryItem(name: "filter", value: SyncFilter.snapshot(rooms).text), QueryItem(name: "set_presence", value: "offline"),
            QueryItem(name: "timeout", value: "0"), QueryItem(name: "use_state_after", value: "true"),
        ]
    }

    /// No body.
    package var body: RequestBody {
        .none
    }

    /// A computed request: the server builds the whole chunk before its first byte (backbone F21).
    package var timeout: TimeoutProfile {
        .computed(attempt: attempt)
    }

    /// The bytes, untouched.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> RawResponseBody {
        RawResponseBody(body: response.body)
    }
}
