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
    /// the link's host as its site (tuwunel passes no site name on) and the image,
    /// decoded from the homeserver's thumbnail and drawn under the text; asking again within the hour makes no second
    /// `preview_url` request; the page and its image are fetched by tuwunel alone (FixtureHTTP sees each once, without a token), and
    /// every request of the app goes to the authenticated media endpoints.
    @Test func cardComesFromTheHomeserverWithItsImage() async throws {
        try await MediaFixture.with(configuration: ServerConfiguration(previews: .localFixtures)) { media in
            try await Self.cardFromTheHomeserver(media)
        }
    }

    /// The body of `cardComesFromTheHomeserverWithItsImage`, on the main actor with the timeline's source.
    static func cardFromTheHomeserver(_ media: MediaFixture) async throws {
        // Arrange
        let site = try Self.site(in: media)
        try generatedPNG(width: 800, height: 420).write(to: site.folder.appending(path: "card.png"))
        let server = try await FixtureHTTP.serve(site.folder)
        try Self.page(
            title: "Fixture page", description: "A page served on this Mac.", siteName: "Fixture", image: server.url("card.png")
        ).write(to: site.folder.appending(path: "page.html"))
        let source = RepositoryLinkPreviews(previews: media.repository, files: media.repository, scale: 2)
        let permit = try Self.permit(server.url("page.html"))

        // Act
        let outcomes = [await source.preview(permit), await source.preview(permit)]
        guard case .preview(let preview) = outcomes[0], let image = preview.image else {
            Issue.record("tuwunel gave no preview with an image: \(outcomes[0])")
            await server.stop()
            return
        }
        let card = LinkPreviewCard(preview, image: await source.image(of: image))
        let log = try await media.mediaRequests()
        let pageRequests = try server.requests()
        await server.stop()

        // Assert
        #expect(outcomes[0] == outcomes[1])
        #expect(card.title == "Fixture page")
        #expect(card.summary == "A page served on this Mac.")
        // tuwunel 1.9.3 does not pass `og:site_name` on, so the card names the site by the link's host.
        #expect(card.site == "127.0.0.1")
        #expect(card.image.map { if case .wide = $0.placement { true } else { false } } == true)
        #expect(log.filter { $0.path == "/_matrix/client/v1/media/preview_url" }.count == 1)
        #expect(log.contains { $0.path.hasPrefix("/_matrix/client/v1/media/thumbnail/") && $0.status == 200 })
        #expect(log.allSatisfy { $0.path.hasPrefix("/_matrix/client/v1/media/") })
        #expect(pageRequests.filter { $0.target.hasPrefix("/page.html") }.count == 1)
        #expect(pageRequests.allSatisfy { $0.authorization == nil })
    }

    /// A homeserver that does not allow previews of the page's address answers with a refusal, and a page with nothing
    /// to preview gives an answer with nothing to show: neither gives a card.
    @Test func refusedOrEmptyPreviewGivesNoCard() async throws {
        // Arrange, Act
        let refused = try await MediaFixture.with { media in try await Self.plainPagePreview(media) }
        let empty = try await MediaFixture.with(configuration: ServerConfiguration(previews: .localFixtures)) { media in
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

/// Why a preview integration test could not set up.
enum PreviewIntegrationError: Error {
    /// The policy gave no permit.
    case noPermit
}
