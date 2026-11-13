package import FabricAPI
package import FabricCore
internal import FabricProtocol

/// The request of one bootstrap chunk (DC 6.5): `GET /_matrix/client/v3/sync` without `since`, filtered to the
/// chunk's rooms when it names them (`BootstrapChunk.filter`), asking the server not to wait.
///
/// A chunk asked again after a failure is the identical request (the same filter, `set_presence` and parameters; only
/// its `attempt` grows the client's deadline, which the server never sees), so a server that finished the first
/// computation late can answer the repeat from its cache (Synapse keeps a finished `/sync` answer under the same
/// request for `sync_response_cache_duration`, two minutes by default) instead of starting again.
///
/// It acknowledges nothing (D1): no `since` is sent and the response's `next_batch`, to-device, device-list and global
/// account-data sections are ignored. It is a separate endpoint type from the stream's `Sync` because it belongs to
/// the coordinator's `maintenance` pool (bootstrap chunks yield to the live stream, ES 1.3.5), and so its body never
/// lands in the stream's `staging/spill/sync.json`: the stream and the chunk are two concurrent readers with one fixed
/// spill name each (backbone 2.1), and the job writes its own `bootstrap.json`.
///
/// It carries the same `set_presence` as the stream's request of the role (DC 6.3 step 2, 6.5): tuwunel sets the
/// requesting device's presence from every `/sync` (F-PN9), so a chunk that sent anything else would overwrite the
/// presence the user chose (a fixed `offline` made every chunk turn the user offline until the next poll).
///
/// ```swift
/// let request = BootstrapSyncRequest(chunk: chunk, presence: .online, attempt: 0)
/// let received = try await sender.send(request, scope: scope, options: options)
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
    /// The filter: the rooms named, or every room for a chunk larger than an address can name.
    package let filter: SyncFilter
    /// The `set_presence` the stream's request would send in the same snapshot: the user's choice in the app.
    package let presence: SyncSetPresence
    /// Consecutive first-byte timeouts of chunk requests, which grow the computed deadline.
    package let attempt: Int

    /// The request of `chunk`, sending `presence` as `set_presence`.
    package init(chunk: BootstrapChunk, presence: SyncSetPresence, attempt: Int) {
        rooms = chunk.rooms
        filter = chunk.filter
        self.presence = presence
        self.attempt = attempt
    }

    /// `/sync`.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("sync")])
    }

    /// The inline snapshot filter, `timeout=0`, the role's `set_presence` and `use_state_after=true`.
    package var query: [QueryItem] {
        [
            QueryItem(name: "filter", value: filter.text), QueryItem(name: "set_presence", value: presence.wireValue),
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
