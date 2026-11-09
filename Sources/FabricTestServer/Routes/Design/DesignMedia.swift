internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import Synchronization

/// The media a design world holds (DESIGN.md 5.2: photos, files, stickers and preview images of rows 1, 2, 4, 6, 8, 9
/// and 11), served on the authenticated media routes Fabric reads (`GET /_matrix/client/v1/media/download` and
/// `thumbnail`, spec v1.11) as tuwunel serves an upload: the bytes with the type they were uploaded with, an `inline`
/// disposition for the types a browser may show and `attachment` for the rest, each with the upload's file name, and
/// 404 `M_NOT_FOUND` for an ID the world never held. A thumbnail is the original (the corpus's images are no larger
/// than the sizes Fabric asks for, where a server answers with the original, and tuwunel answers a thumbnail of a file
/// that is no image, a PDF, with the file itself). `designCorpusScriptsMatchTuwunel` compares each with tuwunel's
/// answer to the same upload.
///
/// The corpus hosts what a peer uploaded (`host(_:contentType:fileName:)`): an in-process peer sends no upload
/// request, so its bytes are placed here, and the event it sends names the URI this returns. Fabric's own uploads (row
/// 17's held upload) go through the content repository as tuwunel serves it: `POST /_matrix/media/v1/create` reserves
/// a media ID with its `unused_expires_at` a day of the server clock away, and `PUT /_matrix/media/v3/upload/{server}/
/// {mediaId}` fills it, answering `{}`; the file's bytes are held and served like any other upload. A `PUT` to an ID the
/// world never reserved, or one already filled, is refused as tuwunel refuses it.
package final class DesignMedia: Sendable {
    /// The server name the URIs carry.
    private let serverName: String
    /// The held media, by media ID.
    private let held = Mutex<[String: HeldMedia]>([:])
    /// The media IDs `create` reserved and no upload filled yet.
    private let reserved = Mutex<Set<String>>([])
    /// The media IDs of identity provider pictures, which the unauthenticated endpoints still serve.
    private let icons = Mutex<Set<String>>([])

    /// How long a reserved media ID stays usable.
    static let reservation = Duration.seconds(86_400)

    /// An empty store for `serverName`.
    init(serverName: String) {
        self.serverName = serverName
    }

    /// Puts a copy of what this store holds, reserved and serves as icons into `other`, a fork's store.
    func copy(into other: DesignMedia) {
        let held = held.withLock { $0 }
        let reserved = reserved.withLock { $0 }
        let icons = icons.withLock { $0 }
        other.held.withLock { $0 = held }
        other.reserved.withLock { $0 = reserved }
        other.icons.withLock { $0 = icons }
    }

    /// Holds `bytes` of `contentType` uploaded as `fileName`; the `mxc://` URI an event names it by. IDs count up from
    /// one, so a corpus build names the same media the same way every run.
    package func host(_ bytes: [UInt8], contentType: String, fileName: String) -> String {
        let id = held.withLock { held in
            let id = "design" + String(held.count + 1)
            held[id] = HeldMedia(bytes: bytes, contentType: contentType, fileName: fileName)
            return id
        }
        return "mxc://\(serverName)/\(id)"
    }

    /// Holds `bytes` of `contentType` as an identity provider's picture (row 21's single sign-on): served like any
    /// upload and also on the deprecated unauthenticated endpoints, which the spec asks a server to keep serving IdP
    /// icons on after it freezes them for everything else (content repository, "Client behaviour"); the URI.
    package func hostIcon(_ bytes: [UInt8], contentType: String, fileName: String) -> String {
        let uri = host(bytes, contentType: contentType, fileName: fileName)
        icons.withLock { _ = $0.insert(String(uri.split(separator: "/").last ?? "")) }
        return uri
    }

    /// The routes: the reservation and the upload, the original and the thumbnail, and the frozen unauthenticated reads.
    func routes() -> [MemoryRoute] {
        let media = "/_matrix/client/v1/media/"
        return [
            MemoryRoute("design.mediaCreate", serving: RequestPattern(.post, CreateContent().path.encoded)) { [self] _, context in
                .answer(.response(create(at: context.now)))
            },
            MemoryRoute("design.mediaUpload", serving: RequestPattern(.put, pathPrefix: APIBase.mediaV3.prefix + "/upload/")) { [self] request, _ in
                .answer(.response(upload(request)))
            },
            MemoryRoute("design.mediaLegacy", serving: RequestPattern(.get, pathPrefix: APIBase.mediaV3.prefix + "/")) { [self] request, _ in
                .answer(.response(legacy(request)))
            },
            MemoryRoute("design.mediaDownload", serving: RequestPattern(.get, pathPrefix: media + "download/")) { [self] request, _ in
                .answer(.response(download(request)))
            },
            MemoryRoute("design.mediaThumbnail", serving: RequestPattern(.get, pathPrefix: media + "thumbnail/")) { [self] request, _ in
                .answer(.response(download(request)))
            },
        ]
    }

    /// A read on the deprecated unauthenticated endpoints (`/_matrix/media/v3/download` or `thumbnail`): an identity
    /// provider's picture as the authenticated routes serve it, anything else 404 `M_NOT_FOUND`, as a server that froze
    /// unauthenticated media answers it.
    private func legacy(_ request: ServerRequest) -> ServerResponse {
        let segments = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count >= 6, ["download", "thumbnail"].contains(segments[3]), segments[4] == serverName, icons.withLock({ $0.contains(segments[5]) }),
            let media = held.withLock({ $0[segments[5]] })
        else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Media not found.")
        }
        return ServerResponse(
            status: 200, headers: [ResponseHeaders.Field(name: "Content-Disposition", value: "\(media.disposition); filename=\"\(media.fileName)\"")],
            body: .bytes(media.bytes, contentType: media.contentType))
    }

    /// Reserves a media ID: its URI and when it expires unused, a day after `now`.
    private func create(at now: ServerInstant) -> ServerResponse {
        let id = held.withLock { held in
            reserved.withLock { reserved in
                let id = "design" + String(held.count + reserved.count + 1)
                reserved.insert(id)
                return id
            }
        }
        return .ok([
            "content_uri": .string("mxc://\(serverName)/\(id)"), "unused_expires_at": .number(JSONNumber(now.advanced(by: Self.reservation).milliseconds)),
        ])
    }

    /// Fills a reserved media ID with the request's file (`PUT …/upload/{serverName}/{mediaId}`, the file's name in
    /// `filename`), answering `{}`; another server's ID is refused 403, and an ID not reserved now (never, or filled
    /// already) 409 `M_CANNOT_OVERWRITE_MEDIA`, as the spec has it.
    private func upload(_ request: ServerRequest) -> ServerResponse {
        let segments = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count == 6, segments[4] == serverName else {
            return .matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Media ID does not belong to this server.")
        }
        let id = segments[5]
        guard reserved.withLock({ $0.remove(id) }) != nil else {
            return .matrixError(status: 409, errcode: "M_CANNOT_OVERWRITE_MEDIA", message: "Media ID already has content.")
        }
        let bytes: [UInt8]
        let contentType: String
        switch request.body {
        case .empty:
            bytes = []
            contentType = "application/octet-stream"
        case .bytes(let body):
            bytes = body
            contentType = "application/octet-stream"
        case .file(let staged):
            bytes = (try? [UInt8](Data(contentsOf: staged.url))) ?? []
            contentType = staged.contentType
        }
        held.withLock { $0[id] = HeldMedia(bytes: bytes, contentType: contentType, fileName: request.queryValue("filename") ?? id) }
        return .ok([:])
    }

    /// The answer to a download or a thumbnail of the media the path names (`…/{serverName}/{mediaId}`, a download
    /// optionally followed by `/{fileName}`).
    private func download(_ request: ServerRequest) -> ServerResponse {
        let segments = ModelRequest(request)?.segments ?? []
        guard segments.count >= 4, segments[2] == serverName, let media = held.withLock({ $0[segments[3]] }) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Media not found.")
        }
        let name = segments.count >= 5 ? segments[4] : media.fileName
        return ServerResponse(
            status: 200, headers: [ResponseHeaders.Field(name: "Content-Disposition", value: "\(media.disposition); filename=\"\(name)\"")],
            body: .bytes(media.bytes, contentType: media.contentType))
    }
}

/// One held upload.
private struct HeldMedia: Sendable {
    /// The bytes.
    let bytes: [UInt8]
    /// The type it was uploaded with.
    let contentType: String
    /// The name it was uploaded with.
    let fileName: String

    /// The disposition tuwunel gives the type: `inline` for the images, audio, video and plain text a browser may show
    /// in place, `attachment` for anything else (a PDF among them).
    var disposition: String {
        let inline = ["image/", "audio/", "video/", "text/plain"]
        return inline.contains { contentType.hasPrefix($0) } ? "inline" : "attachment"
    }
}
