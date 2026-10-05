import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The media locator: the only builder of media requests (C92).
struct MediaLocatorTests {
    /// For a server that advertises v1.11 or later, and for one whose versions are not known yet, every
    /// download is an authenticated endpoint under the client prefix with a token, never the legacy path.
    @Test func authenticatedGenerationUsesOnlyAuthenticatedEndpoints() throws {
        // Arrange
        let uri = try MxcUri("mxc://example.org/AbCd_1-2")
        let known = MediaLocator(generation: .authenticated)
        let unknown = MediaLocator(generation: .unknown)

        // Act
        let original = known.download(uri, name: .serverChoice)
        let named = known.download(uri, name: .named("photo 1.jpg"))
        let fromUnknown = unknown.download(uri, name: .serverChoice)
        let thumbnail = known.thumbnail(uri, .crop96, .still)
        let animated = known.thumbnail(uri, .scale640x480, .animatedIfAvailable)
        let preview = known.preview(try PreviewURL("https://example.com/page?a=b"))

        // Assert
        #expect(original.path.encoded == "/_matrix/client/v1/media/download/example.org/AbCd_1-2")
        #expect(original.auth == .accessToken)
        #expect(original.operation == .getContentAuthed)
        #expect(named.path.encoded == "/_matrix/client/v1/media/download/example.org/AbCd_1-2/photo%201.jpg")
        #expect(fromUnknown == original)
        #expect(thumbnail.path.encoded == "/_matrix/client/v1/media/thumbnail/example.org/AbCd_1-2")
        #expect(thumbnail.query.map { "\($0.name)=\($0.value)" } == ["width=96", "height=96", "method=crop"])
        #expect(animated.query.map { "\($0.name)=\($0.value)" } == ["width=640", "height=480", "method=scale", "animated=true"])
        #expect(thumbnail.kind == .thumbnail)
        #expect(preview.path.encoded == "/_matrix/client/v1/media/preview_url")
        #expect(preview.query == [QueryItem(name: "url", value: "https://example.com/page?a=b")])
        #expect(preview.kind == .preview)
    }

    /// For a server below v1.11 the reads are the legacy endpoints, which need no token.
    @Test func legacyGenerationUsesTheLegacyEndpoints() throws {
        // Arrange
        let uri = try MxcUri("mxc://example.org/abc")
        let locator = MediaLocator(generation: .legacy)

        // Act
        let original = locator.download(uri, name: .serverChoice)
        let thumbnail = locator.thumbnail(uri, .scale320x240, .still)

        // Assert
        #expect(original.operation == .getContent)
        #expect(original.auth == .none)
        #expect(original.path.base == .mediaV3)
        #expect(original.path.segments == [.literal("download"), .parameter("example.org"), .parameter("abc")])
        #expect(thumbnail.operation == .getContentThumbnail)
        #expect(thumbnail.query.map { "\($0.name)=\($0.value)" } == ["width=320", "height=240", "method=scale"])
    }

    /// Uploads allocate an ID with `create` and stream the file to it, or fall back to the direct upload;
    /// both carry the staged file and the name, and the ID of the created URI is the path.
    @Test func uploadsCarryTheStagedFileToTheCreatedId() throws {
        // Arrange
        let locator = MediaLocator(generation: .authenticated)
        let file = StagedFile(url: URL(filePath: "/staged/staged-1"), byteCount: 4096, contentType: "image/png")
        let created = try MxcUri("mxc://example.org/created1")

        // Act
        let create = locator.create()
        let upload = locator.upload(created, file, .named("cat.png"))
        let direct = locator.uploadDirect(file, .serverChoice)

        // Assert
        #expect(type(of: create).method == .post)
        #expect(create.path.base == .mediaV1)
        #expect(upload.path.encoded.hasSuffix("/upload/example.org/created1"))
        #expect(upload.target.hasSuffix("/upload/example.org/created1?filename=cat.png"))
        #expect(upload.body == .file(file))
        #expect(type(of: upload).rateClass == .mediaUpload)
        #expect(direct.target.hasSuffix("/upload"))
        #expect(direct.body == .file(file))
        #expect(type(of: direct).effect == .nonIdempotentWrite)
        #expect(type(of: upload).effect == .idempotentWrite)
    }

    /// Thumbnail sizes are the five buckets of the spec, integers by construction.
    @Test func thumbnailBucketsAreTheSpecSizes() {
        // Arrange
        let buckets = ThumbnailBucket.allCases

        // Act
        let sizes = buckets.map { "\($0.width)x\($0.height)" }
        let methods = buckets.map(\.method)

        // Assert
        #expect(sizes == ["32x32", "96x96", "320x240", "640x480", "800x600"])
        #expect(methods == [.crop, .crop, .scale, .scale, .scale])
    }

    /// A preview URL must be an absolute http(s) URL.
    @Test func previewUrlRefusesOtherSchemes() throws {
        // Arrange
        let bad = ["ftp://example.org", "example.org", "mailto:a@b.c", "https://"]

        // Act
        let failures = bad.map(Self.rejection)

        // Assert
        #expect(failures == [.notHTTP, .notHTTP, .notHTTP, .missingHost])
        #expect(try PreviewURL("HTTPS://Example.org/x").text == "HTTPS://Example.org/x")
    }

    /// Why a preview URL text is refused, or `nil` when it is accepted.
    private static func rejection(of text: String) -> PreviewURLError? {
        do throws(PreviewURLError) {
            _ = try PreviewURL(text)
            return nil
        } catch {
            return error
        }
    }

    /// The media endpoints in the generated types answer their headers as the content of a download.
    @Test func mediaContentReadsTheDownloadHeaders() throws {
        // Arrange
        let response = HTTPResponse(
            status: 200,
            headers: ResponseHeaders(fields: [
                ResponseHeaders.Field(name: "content-type", value: "image/png"),
                ResponseHeaders.Field(name: "Content-Disposition", value: "inline; filename=\"a.png\""),
            ]), body: .memory([1, 2, 3]))

        // Act
        let content = try GetContentAuthed.decode(response)

        // Assert
        #expect(content.contentType == "image/png")
        #expect(content.contentDisposition == "inline; filename=\"a.png\"")
    }
}
