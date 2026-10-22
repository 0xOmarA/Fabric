import FabricAPI
import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Authenticated media redirected with 307 or 308 (`authed-content-repo.yaml`, `downloadRedirect` and
/// `thumbnailRedirect`) through the production coordinator and URLSession transport (ES 1.3.3, 1.3.4): a second fault
/// proxy on another port stands for a content delivery network, which is another origin. Its log records the token
/// each request carried, so it shows whether `Authorization` left the homeserver's origin.
@Suite(.scratchDirectory)
struct MediaRedirectIntegrationTests {
    /// A download the homeserver answers with 307 to another origin arrives from there, and that origin never sees
    /// alice's token, which the homeserver's own request carried.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func authenticatedDownloadFollows307ToOtherOriginWithoutToken() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-redirect-307")) { fixture in
            // Arrange
            let redirect = try await CdnRedirect.start(fixture, status: 307, answer: CdnRedirect.blob)

            // Act
            let downloaded = try await redirect.download()
            let cdn = try await redirect.cdnRequests()
            let homeserver = try await redirect.homeserverRequests()
            await redirect.stop()

            // Assert
            #expect(downloaded == CdnRedirect.payload)
            #expect(cdn.count == 1)
            #expect(cdn.allSatisfy { $0.accessToken == nil })
            #expect(homeserver.map(\.accessToken) == [fixture.alice.accessToken])
        }
    }

    /// The same with 308: the token stays at the homeserver's origin.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func authenticatedDownloadFollows308ToOtherOriginWithoutToken() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-redirect-308")) { fixture in
            // Arrange
            let redirect = try await CdnRedirect.start(fixture, status: 308, answer: CdnRedirect.blob)

            // Act
            let downloaded = try await redirect.download()
            let cdn = try await redirect.cdnRequests()
            await redirect.stop()

            // Assert
            #expect(downloaded == CdnRedirect.payload)
            #expect(cdn.count == 1)
            #expect(cdn.allSatisfy { $0.accessToken == nil })
        }
    }

    /// A thumbnail redirected with 308 to another path of the homeserver's own origin keeps alice's token there.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func authenticatedThumbnailFollows308ToSameOriginWithToken() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-redirect-same")) { fixture in
            // Arrange
            let uri = try await fixture.upload(Data("source".utf8))
            let moved = "/moved/thumbnail"
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v1/media/thumbnail/.*/\(uri.mediaId)$"),
                .replace(
                    ReplacementResponse(status: 308, body: .text(""), contentType: "text/plain", headers: ["Location": fixture.proxy.url.absoluteString + moved]),
                    forward: .never))
            try await fixture.proxy.addRule(
                .exactPath(moved), .replace(ReplacementResponse(status: 200, body: .text(CdnRedirect.payloadText), contentType: "image/png"), forward: .never))
            let destination = try TestScratch.newFolder(named: "redirect-same").appending(path: "thumbnail.bin", directoryHint: .notDirectory)

            // Act
            _ = try await fixture.coordinator.download(
                DownloadRequest(
                    scope: fixture.scope, download: MediaLocator(generation: .authenticated).thumbnail(uri, .scale320x240, .still),
                    options: fixture.options(.visible)),
                into: DownloadTarget(destination: destination), progress: TransferID(owner: "redirect-same", part: .thumbnail))
            let movedRequests = try await fixture.proxy.finishedLog { $0.path == moved }

            // Assert
            #expect((try? Data(contentsOf: destination)) == CdnRedirect.payload)
            #expect(movedRequests.count == 1)
            #expect(movedRequests.map(\.accessToken) == [fixture.alice.accessToken])
        }
    }

    /// The other origin answers 401 to the request it got without a token: the download fails as a plain rejection
    /// of status 401, the credential source never hears of a rejected token, and alice's next request goes out with
    /// her token and succeeds, so the session is intact.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func strippedRedirectAnswered401DoesNotEndSession() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-redirect-401")) { fixture in
            // Arrange
            let redirect = try await CdnRedirect.start(
                fixture, status: 307, answer: ReplacementResponse(status: 401, body: .text(""), contentType: "text/plain"))
            let destination = try CdnRedirect.destination()

            // Act
            let outcome = await netOutcome { () async throws(NetworkFailure) in try await redirect.fetch(into: destination) }
            let owner = try await fixture.coordinator.read(GetTokenOwner(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            let cdn = try await redirect.cdnRequests()
            await redirect.stop()

            // Assert
            #expect(outcome.networkFailure == .rejected(.noMatrixBody, status: 401))
            #expect(fixture.credentials.rejections.isEmpty)
            #expect(owner.value.userId == fixture.alice.userID)
            #expect(cdn.allSatisfy { $0.accessToken == nil })
        }
    }

    /// A 307 to the other origin that redirects back to the homeserver's origin: the hop back carries no token
    /// either, and the bytes still arrive.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func redirectBackToHomeserverAfterOtherOriginNeverCarriesToken() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-redirect-back")) { fixture in
            // Arrange
            let back = "/back/blob"
            try await fixture.proxy.addRule(
                .exactPath(back), .replace(ReplacementResponse(status: 200, body: .text(CdnRedirect.payloadText), contentType: "application/octet-stream"), forward: .never))
            let redirect = try await CdnRedirect.start(
                fixture, status: 307,
                answer: ReplacementResponse(status: 307, body: .text(""), contentType: "text/plain", headers: ["Location": fixture.proxy.url.absoluteString + back]))

            // Act
            let downloaded = try await redirect.download()
            let backRequests = try await fixture.proxy.finishedLog { $0.path == back }
            let cdn = try await redirect.cdnRequests()
            await redirect.stop()

            // Assert
            #expect(downloaded == CdnRedirect.payload)
            #expect(cdn.count == 1)
            #expect(cdn.allSatisfy { $0.accessToken == nil })
            #expect(backRequests.count == 1)
            #expect(backRequests.allSatisfy { $0.accessToken == nil })
        }
    }
}

/// The homeserver's proxy answering one media download with a redirect to `/cdn/blob` on a second proxy, which
/// answers with a made-up response.
struct CdnRedirect: Sendable {
    /// The bytes the other origin serves.
    static let payloadText = "bytes from the content delivery network"
    /// `payloadText` as data.
    static let payload = Data(payloadText.utf8)
    /// The other origin's answer that serves `payload`.
    static let blob = ReplacementResponse(status: 200, body: .text(payloadText), contentType: "application/octet-stream")
    /// The other origin's path.
    static let cdnPath = "/cdn/blob"

    /// The fixture.
    let fixture: NetFixture
    /// The other origin.
    let cdn: FaultProxy
    /// The redirected media.
    let uri: MxcUri

    /// Uploads a media item, starts the other origin with `answer` at `cdnPath`, and makes the homeserver's proxy
    /// answer the item's authenticated download with `status` and `Location` there.
    static func start(_ fixture: NetFixture, status: Int, answer: ReplacementResponse) async throws -> CdnRedirect {
        let uri = try await fixture.upload(Data("never served".utf8))
        let cdn = try await FaultProxy.start(upstream: fixture.instance.baseURL)
        do {
            try await cdn.addRule(.exactPath(cdnPath), .replace(answer, forward: .never))
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v1/media/download/.*/\(uri.mediaId)$"),
                .replace(
                    ReplacementResponse(status: status, body: .text(""), contentType: "text/plain", headers: ["Location": cdn.url.absoluteString + cdnPath]),
                    forward: .never))
        } catch {
            await cdn.stop()
            throw error
        }
        return CdnRedirect(fixture: fixture, cdn: cdn, uri: uri)
    }

    /// Downloads the item through the coordinator into a fresh scratch file and returns the bytes written.
    func download() async throws -> Data {
        let destination = try Self.destination()
        try await fetch(into: destination)
        return try Data(contentsOf: destination)
    }

    /// Downloads the item through the production coordinator into `destination`, throwing its `NetworkFailure`.
    func fetch(into destination: URL) async throws(NetworkFailure) {
        _ = try await fixture.coordinator.download(
            DownloadRequest(
                scope: fixture.scope, download: MediaLocator(generation: .authenticated).download(uri, name: .serverChoice),
                options: fixture.options(.visible)),
            into: DownloadTarget(destination: destination), progress: TransferID(owner: "cdn-redirect", part: .original))
    }

    /// A fresh file in the test's scratch folder.
    static func destination() throws -> URL {
        try TestScratch.newFolder(named: "cdn-redirect").appending(path: "download.bin", directoryHint: .notDirectory)
    }

    /// The other origin's requests, once it finished each.
    func cdnRequests() async throws -> [ProxyLogEntry] {
        try await cdn.finishedLog { $0.path == Self.cdnPath }
    }

    /// The homeserver proxy's requests for the item, once it finished each.
    func homeserverRequests() async throws -> [ProxyLogEntry] {
        try await fixture.proxy.finishedLog { $0.path.hasSuffix("/\(uri.mediaId)") && $0.path.contains("/media/download/") }
    }

    /// Stops the other origin.
    func stop() async {
        await cdn.stop()
    }
}
