import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Link preview cards against tuwunel (ES 1.5.8, C4): the timeline's production preview source
/// (`RepositoryLinkPreviews` over the account's media repository) asks tuwunel's authenticated `preview_url` for a page
/// a local server (FixtureHTTP) serves, so no test needs the internet; tuwunel fetches the page and its image, and the
/// app fetches only from the homeserver.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPreviewCardIntegrationTests {
    /// A page with a title, a description, a site name and an 800 × 420 image gives a card with the title, the description,
    /// the link's host as its site (tuwunel 1.9.3 passes no `og:site_name` on) and the image,
    /// decoded from the homeserver's thumbnail and drawn under the text; asking again within the hour makes no second
    /// `preview_url` request; the page and its image are fetched by tuwunel alone (FixtureHTTP sees each once, without a token), and
    /// every request of the app goes to the authenticated media endpoints.
    @Test func cardComesFromTheHomeserverWithItsImage() async throws {
        // Arrange
        let configuration = ServerConfiguration(previews: .localFixtures)

        // Act
        let seen = try await MediaFixture.with(configuration: configuration) { media in try await Self.cardFromTheHomeserver(media) }

        // Assert
        #expect(seen.sameAnswerTwice)
        #expect(seen.title == "Fixture page")
        #expect(seen.summary == "A page served on this Mac.")
        #expect(seen.site == "127.0.0.1")
        #expect(seen.wideImage)
        #expect(seen.previewRequests == 1)
        #expect(seen.thumbnailFetched)
        #expect(seen.onlyAuthenticatedMedia)
        #expect(seen.pageFetches == 1)
        #expect(seen.pageFetchesCarriedNoToken)
    }

    /// Serves the page, asks the timeline's source for its preview twice and for its image once, and reports what the
    /// card shows and what the homeserver and the page server saw.
    static func cardFromTheHomeserver(_ media: MediaFixture) async throws -> CardObservation {
        let site = try site(in: media)
        try generatedPNG(width: 800, height: 420).write(to: site.folder.appending(path: "card.png"))
        let server = try await FixtureHTTP.serve(site.folder)
        try page(title: "Fixture page", description: "A page served on this Mac.", siteName: "Fixture", image: server.url("card.png"))
            .write(to: site.folder.appending(path: "page.html"))
        let source = RepositoryLinkPreviews(previews: media.repository, files: media.repository, scale: 2)
        let permit = try permit(server.url("page.html"))
        let outcomes = [await source.preview(permit), await source.preview(permit)]
        guard case .preview(let preview) = outcomes[0], let image = preview.image else {
            await server.stop()
            throw PreviewIntegrationError.noPreview(String(describing: outcomes[0]))
        }
        let card = LinkPreviewCard(preview, image: await source.image(of: image))
        let log = try await media.mediaRequests()
        let pageRequests = try server.requests()
        await server.stop()
        return CardObservation(
            sameAnswerTwice: outcomes[0] == outcomes[1], title: card.title, summary: card.summary, site: card.site,
            wideImage: card.image.map { if case .wide = $0.placement { true } else { false } } ?? false,
            previewRequests: log.filter { $0.path == "/_matrix/client/v1/media/preview_url" }.count,
            thumbnailFetched: log.contains { $0.path.hasPrefix("/_matrix/client/v1/media/thumbnail/") && $0.status == 200 },
            onlyAuthenticatedMedia: log.allSatisfy { $0.path.hasPrefix("/_matrix/client/v1/media/") },
            pageFetches: pageRequests.filter { $0.target.hasPrefix("/page.html") }.count,
            pageFetchesCarriedNoToken: pageRequests.allSatisfy { $0.authorization == nil })
    }

    /// A homeserver that does not allow previews of the page's address answers with a refusal, and a page with nothing
    /// to preview gives an answer with nothing to show: neither gives a card.
    @Test func refusedOrEmptyPreviewGivesNoCard() async throws {
        // Arrange
        let allowing = ServerConfiguration(previews: .localFixtures)

        // Act
        let refused = try await MediaFixture.with { media in try await Self.plainPagePreview(media) }
        let empty = try await MediaFixture.with(configuration: allowing) { media in
            try await Self.plainPagePreview(media)
        }

        // Assert
        guard case .unavailable(.network) = refused else {
            Issue.record("a server without allowed preview domains gave something other than a refusal: \(refused)")
            return
        }
        #expect(empty == .unavailable(.empty))
    }

    /// The timeline source's preview of a page with no OpenGraph tags and no title.
    static func plainPagePreview(_ media: MediaFixture) async throws -> LinkPreviewOutcome {
        let site = try site(in: media)
        try Data("<html><body>nothing to see</body></html>".utf8).write(to: site.folder.appending(path: "plain.html"))
        let server = try await FixtureHTTP.serve(site.folder)
        let source = RepositoryLinkPreviews(previews: media.repository, files: media.repository, scale: 2)
        let outcome = await source.preview(try permit(server.url("plain.html")))
        await server.stop()
        return outcome
    }

    /// A folder for the page server.
    static func site(in media: MediaFixture) throws -> (folder: URL, unused: Void) {
        let folder = media.scratch.appending(path: "site-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, ())
    }

    /// An HTML page with OpenGraph tags.
    static func page(title: String, description: String, siteName: String, image: String) -> Data {
        Data(
            """
            <html><head>
            <meta property="og:title" content="\(title)">
            <meta property="og:description" content="\(description)">
            <meta property="og:site_name" content="\(siteName)">
            <meta property="og:image" content="\(image)">
            </head><body>x</body></html>
            """.utf8)
    }

    /// The policy's permit for `url` alone in an unencrypted room with the default settings.
    static func permit(_ url: String) throws -> PreviewPermit {
        let decision = PreviewPolicy.decide(
            room: .unencrypted, settings: .standard, roomSetting: .allowed, access: .member, links: [MessageLink(text: url, placement: .prose)])
        guard case .request(let permits) = decision, let permit = permits.all.first else {
            throw PreviewIntegrationError.noPermit
        }
        return permit
    }
}

/// What the card test saw.
struct CardObservation: Sendable {
    /// Whether asking twice gave the same answer.
    let sameAnswerTwice: Bool
    /// The card's title.
    let title: String?
    /// The card's description.
    let summary: String?
    /// The card's site.
    let site: String
    /// Whether the image is drawn under the text.
    let wideImage: Bool
    /// The `preview_url` requests the homeserver got.
    let previewRequests: Int
    /// Whether the image came as a homeserver thumbnail.
    let thumbnailFetched: Bool
    /// Whether every request went to the authenticated media endpoints.
    let onlyAuthenticatedMedia: Bool
    /// The page server's fetches of the page.
    let pageFetches: Int
    /// Whether no fetch of the page server carried a token.
    let pageFetchesCarriedNoToken: Bool
}

/// Why a preview integration test could not set up.
enum PreviewIntegrationError: Error {
    /// The policy gave no permit.
    case noPermit
    /// tuwunel gave no preview with an image.
    case noPreview(String)
}
