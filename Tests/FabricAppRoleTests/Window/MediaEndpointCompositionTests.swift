import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricMedia
import FabricRuntime
import FabricStore
import FabricUI
import FabricTestScratchTesting
import Foundation
import Testing

/// The media endpoints of the composed app follow the account's stored server facts (C92, ES 1.2.5): the repository the
/// window uses starts with the generation the facts the last owner recorded imply, and follows the facts the app's own
/// owner records after refreshing `/versions`, so a v1.11 server's `M_UNRECOGNIZED` never sends a download to the legacy
/// endpoints and a legacy-only server is asked there first.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaEndpointCompositionTests {
    /// Facts an earlier owner recorded for a server that advertises only versions before v1.11 make the room list's
    /// avatar (its standard rows show room photos) go straight to the legacy thumbnail endpoint, never to the
    /// authenticated one first.
    @Test func storedLegacyFactsSendTheFirstThumbnailToTheLegacyEndpoint() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!pictured:fabric.test"), name: "Pictured", avatar: "room-face")], in: account.key)
        let facts = try Self.facts(versions: ["r0.6.1", "v1.5"])
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try ServerFactsRecord.record(facts, in: &txn)
        }
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        composition.window?.session?.list.setDensity(.standard)
        await scene.settle { scene.transport.paths.contains { $0.hasSuffix("/thumbnail/fabric.test/room-face") } }
        let paths = scene.transport.paths
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(paths.contains("/_matrix/media/v3/thumbnail/fabric.test/room-face"))
        #expect(!paths.contains("/_matrix/client/v1/media/thumbnail/fabric.test/room-face"))
    }

    /// Facts an earlier owner recorded for a v1.11 server make a download the authenticated endpoint does not recognise
    /// fail as that rejection, also when it was asked for before the runtime started; the window's repository never
    /// retries it at the legacy endpoint.
    @Test func storedAuthenticatedFactsKeepAnUnrecognisedDownloadOffTheLegacyEndpoint() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let facts = try Self.facts(versions: ["v1.10", "v1.11"])
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try ServerFactsRecord.record(facts, in: &txn)
        }
        Self.answerDownloads(of: "modern", on: scene.transport)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let repository = try #require(composition.window?.session?.surface.media.repository)

        // Act
        let subscription = try await Self.subscribe(to: "modern", in: repository)
        await scene.milestones.waitFor("runtimeStarted")
        let state = await Self.settled(subscription, in: repository, scene: scene)
        let paths = scene.transport.paths
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(state == .failed(.network(.rejected(.unrecognized, status: 404)), .onUserAction))
        #expect(paths.contains(Self.authenticatedDownload("modern")))
        #expect(!paths.contains(Self.legacyDownload("modern")))
    }

    /// With nothing recorded yet, the app's owner refreshes the server facts when it acquires the account, records the
    /// v1.11 `/versions` its server answers, and the window's repository follows: a download the authenticated endpoint
    /// does not recognise then fails as that rejection instead of falling back to the legacy endpoint.
    @Test func ownersRefreshedFactsReachTheWindowsRepository() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.10","v1.11"]}"#)
        Self.answerDownloads(of: "fresh", on: scene.transport)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let repository = try #require(composition.window?.session?.surface.media.repository)

        // Act
        await scene.settle(untilAsync: { await repository.endpointGeneration == .authenticated })
        let state = await Self.settled(try await Self.subscribe(to: "fresh", in: repository), in: repository, scene: scene)
        let stored = try await scene.read(account.key) { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }
        let paths = scene.transport.paths
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(stored.mediaEndpointGeneration == .authenticated)
        #expect(state == .failed(.network(.rejected(.unrecognized, status: 404)), .onUserAction))
        #expect(!paths.contains(Self.legacyDownload("fresh")))
    }

    /// Facts whose `/versions` lists `versions`, every other fact never fetched.
    static func facts(versions: [String]) throws -> ServerFacts {
        ServerFacts(
            versions: .known(SupportedVersions(versions: versions)), capabilities: .unknown(.notYetLoaded), mediaConfig: .unknown(.notYetLoaded),
            authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
    }

    /// Scripts the authenticated download of `media` to answer `M_UNRECOGNIZED` and the legacy one to answer bytes, so
    /// a fallback would succeed where the authenticated read fails.
    static func answerDownloads(of media: String, on transport: CountingTransport) {
        transport.answer(.get, authenticatedDownload(media), status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        transport.answer(.get, legacyDownload(media), status: 200, body: #"{"legacy":true}"#)
    }

    /// A subscription to the original of `mxc://fabric.test/<media>` in `repository`, made before the repository runs
    /// when the caller subscribes before the runtime started, so its fetch uses the endpoints the repository started with.
    static func subscribe(to media: String, in repository: MediaRepository) async throws -> MediaSubscription {
        let key = try MediaResourceKey(source: .plain(try MxcUri("mxc://fabric.test/\(media)")), variant: .original)
        let request = MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic)
        return await repository.subscribe(request, for: MediaConsumer())
    }

    /// The first settled state `subscription` reports, read inside the scene (`AppScene.settled(_:)`), after which the
    /// subscription is released. A fetch that never settles fails the wait once the scene comes to rest: the wait
    /// records its issue and cancels the read, whose cancellation ends the stream's iteration (`TrackedStream`), and the
    /// answer is `nil`.
    static func settled(
        _ subscription: MediaSubscription, in repository: MediaRepository, scene: AppScene, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> MediaFetchState? {
        let settled = await scene.settled(sourceLocation: sourceLocation) { () async -> MediaFetchState? in
            for await state in subscription.states {
                switch state {
                case .ready, .failed:
                    return state
                case .idle, .queued, .downloading, .verifying, .decoding:
                    continue
                }
            }
            return nil
        }
        await repository.release(subscription)
        return settled
    }

    /// The authenticated download path of `media`.
    static func authenticatedDownload(_ media: String) -> String {
        "/_matrix/client/v1/media/download/fabric.test/\(media)"
    }

    /// The legacy download path of `media`.
    static func legacyDownload(_ media: String) -> String {
        "/_matrix/media/v3/download/fabric.test/\(media)"
    }
}
