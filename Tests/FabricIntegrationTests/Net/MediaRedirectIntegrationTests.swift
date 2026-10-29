import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Authenticated media redirected with 307 or 308 (`authed-content-repo.yaml`, `downloadRedirect` and
/// `thumbnailRedirect`) through the production coordinator and URLSession transport (ES 1.3.3, 1.3.4). The subject is
/// URLSession's redirect handling and Fabric's delegate, so two fault proxies on loopback stand in for the servers:
/// one is the homeserver, the other, on another port, a content delivery network, which is another origin. Each
/// answers from its rules alone (no server behind either), and each log records the token every request carried, so
/// the logs show whether `Authorization` left the homeserver's origin.
@Suite(.scratchDirectory)
struct MediaRedirectIntegrationTests {
    /// A download the homeserver answers with 307 to another origin arrives from there, and that origin never sees
    /// the token, which the homeserver's own request carried.
    @Test func authenticatedDownloadFollows307ToOtherOriginWithoutToken() async throws {
        try await RedirectRig.with { rig in
            // Arrange
            try await rig.redirectDownload(status: 307, cdnAnswer: RedirectRig.blob)

            // Act
            let downloaded = try await rig.download()
            let cdn = try await rig.cdnRequests()
            let homeserver = try await rig.homeserverDownloads()

            // Assert
            #expect(downloaded == RedirectRig.payload)
            #expect(cdn.map(\.accessToken) == [nil])
            #expect(homeserver.map(\.accessToken) == [RedirectRig.token])
        }
    }

    /// The same with 308: the token stays at the homeserver's origin.
    @Test func authenticatedDownloadFollows308ToOtherOriginWithoutToken() async throws {
        try await RedirectRig.with { rig in
            // Arrange
            try await rig.redirectDownload(status: 308, cdnAnswer: RedirectRig.blob)

            // Act
            let downloaded = try await rig.download()
            let cdn = try await rig.cdnRequests()
            let homeserver = try await rig.homeserverDownloads()

            // Assert
            #expect(downloaded == RedirectRig.payload)
            #expect(cdn.map(\.accessToken) == [nil])
            #expect(homeserver.map(\.accessToken) == [RedirectRig.token])
        }
    }

    /// A thumbnail redirected with 308 to another path of the homeserver's own origin keeps the token there.
    @Test func authenticatedThumbnailFollows308ToSameOriginWithToken() async throws {
        try await RedirectRig.with { rig in
            // Arrange
            let moved = "/moved/thumbnail"
            try await rig.home.addRule(
                ProxyMatch(path: "^/_matrix/client/v1/media/thumbnail/.*/\(RedirectRig.media.mediaId)$"),
                .replace(
                    ReplacementResponse(status: 308, body: .text(""), contentType: "text/plain", headers: ["Location": rig.home.url.absoluteString + moved]),
                    forward: .never))
            try await rig.home.addRule(
                .exactPath(moved), .replace(ReplacementResponse(status: 200, body: .text(RedirectRig.payloadText), contentType: "image/png"), forward: .never))
            let destination = try RedirectRig.destination()

            // Act
            _ = try await rig.coordinator.download(
                DownloadRequest(
                    scope: rig.scope, download: MediaLocator(generation: .authenticated).thumbnail(RedirectRig.media, .scale320x240, .still),
                    options: rig.options()),
                into: DownloadTarget(destination: destination), progress: TransferID(owner: "redirect-same", part: .thumbnail))
            let movedRequests = try await rig.home.log().filter { $0.path == moved }

            // Assert
            #expect((try? Data(contentsOf: destination)) == RedirectRig.payload)
            #expect(movedRequests.map(\.accessToken) == [RedirectRig.token])
        }
    }

    /// The other origin answers 401 to the request it got without a token: the download fails as a plain rejection
    /// of status 401, the credential source never hears of a rejected token, and the account's next request goes
    /// out with its token and succeeds, so the session is intact.
    @Test func strippedRedirectAnswered401DoesNotEndSession() async throws {
        try await RedirectRig.with { rig in
            // Arrange
            try await rig.redirectDownload(status: 307, cdnAnswer: ReplacementResponse(status: 401, body: .text(""), contentType: "text/plain"))
            try await rig.home.addRule(
                .exactPath("/_matrix/client/v3/account/whoami"),
                .replace(ReplacementResponse(status: 200, body: .json(["user_id": "@alice:redirect.test", "device_id": "REDIRECTED"])), forward: .never))
            let destination = try RedirectRig.destination()

            // Act
            let outcome = await netOutcome { () async throws(NetworkFailure) in try await rig.fetch(into: destination) }
            let owner = await netOutcome { () async throws(NetworkFailure) in
                try await rig.coordinator.read(GetTokenOwner(), scope: rig.scope, options: ReadOptions(base: rig.options())).value
            }
            let whoami = try await rig.home.log().filter { $0.path == "/_matrix/client/v3/account/whoami" }
            let cdn = try await rig.cdnRequests()

            // Assert
            #expect(outcome.networkFailure == .rejected(.noMatrixBody, status: 401))
            #expect(rig.credentials.rejections.isEmpty)
            #expect((try? owner.get())?.userId == (try UserId("@alice:redirect.test")))
            #expect(whoami.map(\.accessToken) == [RedirectRig.token])
            #expect(cdn.map(\.accessToken) == [nil])
        }
    }

    /// A 307 to the other origin that redirects back to the homeserver's origin: the hop back carries no token
    /// either, and the bytes still arrive.
    @Test func redirectBackToHomeserverAfterOtherOriginNeverCarriesToken() async throws {
        try await RedirectRig.with { rig in
            // Arrange
            let back = "/back/blob"
            try await rig.home.addRule(
                .exactPath(back), .replace(ReplacementResponse(status: 200, body: .text(RedirectRig.payloadText), contentType: "application/octet-stream"), forward: .never))
            try await rig.redirectDownload(
                status: 307,
                cdnAnswer: ReplacementResponse(status: 307, body: .text(""), contentType: "text/plain", headers: ["Location": rig.home.url.absoluteString + back]))

            // Act
            let downloaded = try await rig.download()
            let backRequests = try await rig.home.log().filter { $0.path == back }
            let cdn = try await rig.cdnRequests()

            // Assert
            #expect(downloaded == RedirectRig.payload)
            #expect(cdn.map(\.accessToken) == [nil])
            #expect(backRequests.map(\.accessToken) == [nil])
        }
    }
}

/// The production coordinator (URLSession transport, a fixed token that records rejections, the test clock) in front
/// of two fault proxies with no server behind them: `home` is the account's homeserver and `cdn` another origin.
struct RedirectRig: Sendable {
    /// The token the account's requests carry.
    static let token = "token-of-the-redirected-account"
    /// The redirected media, which no server holds: the homeserver's rules answer for it.
    static let media = try! MxcUri("mxc://redirect.test/redirectedMedia")
    /// The bytes the other origin serves.
    static let payloadText = "bytes from the content delivery network"
    /// `payloadText` as data.
    static let payload = Data(payloadText.utf8)
    /// The other origin's answer that serves `payload`.
    static let blob = ReplacementResponse(status: 200, body: .text(payloadText), contentType: "application/octet-stream")
    /// The other origin's path.
    static let cdnPath = "/cdn/blob"

    /// The homeserver's origin.
    let home: FaultProxy
    /// The other origin.
    let cdn: FaultProxy
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// The account.
    let account: AccountKey
    /// The account's token as the coordinator reads it, with every rejection the coordinator reported.
    let credentials: RecordingToken

    /// Starts both proxies and the coordinator, runs `body` and stops everything. Neither proxy forwards anything:
    /// their upstream is the discard port, so a request no rule answers fails instead of reaching a server.
    static func with<Result: Sendable>(_ body: @Sendable (RedirectRig) async throws -> Result) async throws -> Result {
        guard let nowhere = URL(string: "http://127.0.0.1:9") else {
            throw RedirectRigError.noDiscardAddress
        }
        let home = try await FaultProxy.start(upstream: nowhere)
        let cdn: FaultProxy
        do {
            cdn = try await FaultProxy.start(upstream: nowhere)
        } catch {
            await home.stop()
            throw error
        }
        let account = try AccountKey("0a090a090a090a090a090a090a090a09")
        let credentials = RecordingToken(token: AccessToken(token))
        let clocks = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: home.url.absoluteString)),
                credentials: credentials, transport: URLSessionTransport(appVersion: "test"), time: clocks.timeSource, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let rig = RedirectRig(home: home, cdn: cdn, coordinator: coordinator, account: account, credentials: credentials)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                result = .success(try await body(rig))
            } catch {
                result = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return result
        }
        await cdn.stop()
        await home.stop()
        return try result.get()
    }

    /// The account's scope.
    var scope: RequestScope { .account(account) }

    /// Visible-priority options with a fresh trace.
    func options() -> SendOptions {
        SendOptions(priority: .visible, dependency: .homeserverOnly, trace: .random())
    }

    /// Makes the other origin answer `cdnPath` with `cdnAnswer`, and the homeserver answer the media's authenticated
    /// download with `status` and `Location` there.
    func redirectDownload(status: Int, cdnAnswer: ReplacementResponse) async throws {
        try await cdn.addRule(.exactPath(Self.cdnPath), .replace(cdnAnswer, forward: .never))
        try await home.addRule(
            ProxyMatch(path: "^/_matrix/client/v1/media/download/.*/\(Self.media.mediaId)$"),
            .replace(
                ReplacementResponse(status: status, body: .text(""), contentType: "text/plain", headers: ["Location": cdn.url.absoluteString + Self.cdnPath]),
                forward: .never))
    }

    /// Downloads the media through the coordinator into a fresh scratch file and returns the bytes written.
    func download() async throws -> Data {
        let destination = try Self.destination()
        try await fetch(into: destination)
        return try Data(contentsOf: destination)
    }

    /// Downloads the media through the production coordinator into `destination`, throwing its `NetworkFailure`.
    func fetch(into destination: URL) async throws(NetworkFailure) {
        _ = try await coordinator.download(
            DownloadRequest(
                scope: scope, download: MediaLocator(generation: .authenticated).download(Self.media, name: .serverChoice), options: options()),
            into: DownloadTarget(destination: destination), progress: TransferID(owner: "cdn-redirect", part: .original))
    }

    /// A fresh file in the test's scratch folder.
    static func destination() throws -> URL {
        try TestScratch.newFolder(named: "cdn-redirect").appending(path: "download.bin", directoryHint: .notDirectory)
    }

    /// The requests the other origin received for `cdnPath`. Each arrived before the answer that completed the
    /// download, so the log holds it without waiting.
    func cdnRequests() async throws -> [ProxyLogEntry] {
        try await cdn.log().filter { $0.path == Self.cdnPath }
    }

    /// The homeserver's requests for the media's download.
    func homeserverDownloads() async throws -> [ProxyLogEntry] {
        try await home.log().filter { $0.path.hasSuffix("/\(Self.media.mediaId)") && $0.path.contains("/media/download/") }
    }
}

/// Why a redirect rig could not start.
enum RedirectRigError: Error {
    /// The discard address did not form a URL.
    case noDiscardAddress
}

/// A token that never changes and keeps every rejection the coordinator reports, so a test can show that an answer
/// did or did not end the session (backbone 5.1: a rejected token is the only path to a soft logout).
final class RecordingToken: CredentialSource {
    /// The token.
    private let token: AccessToken
    /// The rejections reported so far.
    private let reported = Mutex<[TokenRejection]>([])

    /// A source handing out `token`.
    init(token: AccessToken) {
        self.token = token
    }

    /// The rejections the coordinator reported, oldest first.
    var rejections: [TokenRejection] { reported.withLock { $0 } }

    /// The token at the initial generation.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(token, .initial, .member)
    }

    /// Keeps the rejection; no refresh exists here, so the session ends as a reader's would.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        reported.withLock { $0.append(rejection) }
        return .softLoggedOut
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }
}
