internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import Synchronization

/// The content repository of a `MemoryHomeserver` as a spec-following server keeps it (`content-repo.yaml`): `POST
/// /_matrix/media/v1/create` reserves a media ID, `PUT /_matrix/media/v3/upload/{serverName}/{mediaId}` fills a reserved
/// one, `POST /_matrix/media/v3/upload` stores under a new ID, and `GET /_matrix/client/v1/media/download/{serverName}/
/// {mediaId}` serves what is stored, 404 `M_NOT_FOUND` for anything else (a reserved ID that was never filled included).
///
/// A file is stored when its upload request arrives, which is once its whole body reached the server: with
/// `MemoryHomeserver.flowBodies(of:)`, a body cut on the way never arrives and stores nothing. `holdAnswers()` makes an
/// upload park after it stored its file, as a server that has the bytes but has not answered yet; the test answers it
/// with `answerHeldUploads()`, and a caller that gives up meanwhile leaves the file stored, as a closed connection
/// leaves a server's write in place. Its state is behind its own lock, taken inside the server's critical section only.
///
/// ```swift
/// let media = MediaRepository(serverName: "fabric.test")
/// media.install(on: server)
/// #expect(media.stored.isEmpty)
/// ```
package final class MediaRepository: Sendable {
    /// The server name the URIs carry.
    package let serverName: String
    /// Reserved and stored media, and whether uploads park after storing.
    private let state = Mutex(RepositoryState())

    /// An empty repository for `serverName`.
    package init(serverName: String) {
        self.serverName = serverName
    }

    /// The requests of the content repository's uploads to a reserved ID.
    package static let reservedUploads = RequestPattern(.put, pathPrefix: APIBase.mediaV3.prefix + "/upload/")
    /// `POST /_matrix/media/v1/create`.
    package static let creations = RequestPattern(.post, CreateContent().path.encoded)

    /// Adds the repository's routes to `server`.
    package func install(on server: MemoryHomeserver) {
        server.addRoute(MemoryRoute("media.create", serving: Self.creations) { [self] _, _ in
            .answer(.response(create()))
        })
        server.addRoute(MemoryRoute("media.upload", serving: Self.reservedUploads) { [self] request, _ in
            upload(request)
        })
        server.addRoute(MemoryRoute("media.uploadDirect", serving: RequestPattern(.post, APIBase.mediaV3.prefix + "/upload")) { [self] request, _ in
            uploadDirect(request)
        })
        server.addRoute(MemoryRoute("media.download", serving: RequestPattern(.get, pathPrefix: "/_matrix/client/v1/media/download/")) { [self] request, _ in
            .answer(.response(download(request)))
        })
    }

    /// Makes every later upload park once it stored its file, until `answerHeldUploads(on:)`.
    package func holdAnswers() {
        state.withLock { $0.holdAnswers = true }
    }

    /// Lets later uploads be answered at once again and answers the parked ones on `server` with `200 {}`.
    package func answerHeldUploads(on server: MemoryHomeserver) {
        state.withLock { $0.holdAnswers = false }
        while server.answer(Self.reservedUploads, with: .ok([:])) != nil {}
    }

    /// The stored files by media ID.
    package var stored: [String: [UInt8]] {
        state.withLock { $0.stored }
    }

    /// The media IDs reserved and never filled.
    package var reserved: Set<String> {
        state.withLock { $0.reserved }
    }

    /// Reserves a media ID, its `unused_expires_at` a day of server time away.
    private func create() -> ServerResponse {
        let id = state.withLock { state -> String in
            state.next += 1
            let id = "media\(state.next)"
            state.reserved.insert(id)
            return id
        }
        return .ok(["content_uri": .string("mxc://\(serverName)/\(id)")])
    }

    /// Fills a reserved ID with the request's file: 403 for another server's ID, 409 `M_CANNOT_OVERWRITE_MEDIA` for one
    /// not reserved now; parks after storing while `holdAnswers()` holds.
    private func upload(_ request: ServerRequest) -> RouteReply {
        let segments = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count == 6, segments[4] == serverName else {
            return .answer(.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Media ID does not belong to this server.")))
        }
        let bytes = Self.bytes(of: request)
        let hold = state.withLock { state -> Bool? in
            guard state.reserved.remove(segments[5]) != nil else {
                return nil
            }
            state.stored[segments[5]] = bytes
            return state.holdAnswers
        }
        switch hold {
        case .none: return .answer(.response(.matrixError(status: 409, errcode: "M_CANNOT_OVERWRITE_MEDIA", message: "Media ID already has content.")))
        case .some(true): return .park
        case .some(false): return .answer(.response(.ok([:])))
        }
    }

    /// Stores the request's file under a new ID.
    private func uploadDirect(_ request: ServerRequest) -> RouteReply {
        let bytes = Self.bytes(of: request)
        let id = state.withLock { state -> String in
            state.next += 1
            let id = "media\(state.next)"
            state.stored[id] = bytes
            return id
        }
        return .answer(.response(.ok(["content_uri": .string("mxc://\(serverName)/\(id)")])))
    }

    /// The stored file the path names, 404 `M_NOT_FOUND` for anything else.
    private func download(_ request: ServerRequest) -> ServerResponse {
        let segments = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count >= 7, segments[5] == serverName, let bytes = state.withLock({ $0.stored[segments[6]] }) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Media not found.")
        }
        return ServerResponse(status: 200, headers: [], body: .bytes(bytes, contentType: "application/octet-stream"))
    }

    /// The bytes of an upload's body.
    private static func bytes(of request: ServerRequest) -> [UInt8] {
        switch request.body {
        case .empty: []
        case .bytes(let body): body
        case .file(let staged): (try? [UInt8](Data(contentsOf: staged.url))) ?? []
        }
    }
}

/// The state of a `MediaRepository`.
private struct RepositoryState {
    /// Reserved, unfilled IDs.
    var reserved: Set<String> = []
    /// Stored files by ID.
    var stored: [String: [UInt8]] = [:]
    /// Whether uploads park after storing.
    var holdAnswers = false
    /// The last ID handed out.
    var next = 0
}
