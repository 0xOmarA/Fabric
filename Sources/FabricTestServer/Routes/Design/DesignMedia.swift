internal import FabricAPI
internal import FabricCore
internal import FabricJSON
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
/// request, so its bytes are placed here, and the event it sends names the URI this returns. Fabric's own uploads are
/// not served: no built row has Fabric upload (row 17's held upload is a render-time state).
package final class DesignMedia: Sendable {
    /// The server name the URIs carry.
    private let serverName: String
    /// The held media, by media ID.
    private let held = Mutex<[String: HeldMedia]>([:])

    /// An empty store for `serverName`.
    init(serverName: String) {
        self.serverName = serverName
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

    /// The routes: the original and the thumbnail.
    func routes() -> [MemoryRoute] {
        let media = "/_matrix/client/v1/media/"
        return [
            MemoryRoute("design.mediaDownload", serving: RequestPattern(.get, pathPrefix: media + "download/")) { [self] request, _ in
                .answer(.response(download(request)))
            },
            MemoryRoute("design.mediaThumbnail", serving: RequestPattern(.get, pathPrefix: media + "thumbnail/")) { [self] request, _ in
                .answer(.response(download(request)))
            },
        ]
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
