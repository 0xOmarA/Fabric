package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import Foundation

/// The OpenGraph data the homeserver extracted from a page (`preview_url`, ES 1.5.8).
///
/// Every field is untrusted text the server copied from the page; the image is an `mxc` URI the server
/// stored, fetched through the media repository like any other image (previews pool). The image's declared
/// size reserves space only, as every declared media measure does (C93).
package struct LinkPreview: Sendable, Hashable {
    /// The previewed page.
    package let url: PreviewURL
    /// `og:title`.
    package let title: String?
    /// `og:description`.
    package let summary: String?
    /// `og:site_name`.
    package let siteName: String?
    /// `og:image`, when it is an `mxc` URI.
    package let image: PreviewImage?

    /// Parses a `preview_url` response body; `nil` when it is not a JSON object or carries nothing to show.
    package init?(url: PreviewURL, body: Data) {
        guard let document = try? JSONDocument.parse(body), var fields = try? ContentFields(document.root) else {
            return nil
        }
        let text = { (key: JSONKey) -> String? in
            fields.lenient(key, as: String.self).flatMap { $0.isEmpty ? nil : $0 }
        }
        title = text("og:title")
        summary = text("og:description")
        siteName = text("og:site_name")
        let uri = fields.lenient("og:image", as: MxcUri.self)
        let size = DeclaredSize.read(from: &fields, width: "og:image:width", height: "og:image:height")
        image = uri.map { PreviewImage(uri: $0, size: size) }
        self.url = url
        guard title != nil || summary != nil || image != nil else {
            return nil
        }
    }
}

/// The image of a preview.
package struct PreviewImage: Sendable, Hashable {
    /// Where the server stored it.
    package let uri: MxcUri
    /// Its declared size.
    package let size: DeclaredSize
}

/// What a preview request produced. A failure renders nothing and never affects the message (MEDIA-08).
package enum LinkPreviewOutcome: Sendable, Equatable {
    /// Something to show.
    case preview(LinkPreview)
    /// Nothing to show.
    case unavailable(PreviewUnavailable)
}

/// Why a preview has nothing to show.
package enum PreviewUnavailable: Sendable, Equatable {
    /// The request failed.
    case network(NetworkFailure)
    /// The server's answer held no title, description or image, or was not a JSON object.
    case empty
    /// The answer could not be stored for parsing.
    case storage(MediaStorageFailure)
}
