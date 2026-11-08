import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricWork
import Foundation
import Synchronization
import Testing

/// A history bundle shared with a guest reaches its production owner, which downloads and imports it (EI 1.30, 1.36;
/// spec "Sharing room keys for past messages"; guest_access.md lists the authenticated media download from v1.12). Pat,
/// an `InProcessPeer`, shares his encrypted room's history as a client without the spec's cross-signing check does
/// (`InProcessPeer.shareHistory`): Fabric itself sends a bundle only to cross-signed devices (`HistoryRecipients`, the
/// spec's MUST), and a guest has no cross-signing identity, so no Fabric member's invite ever carries one to a guest.
/// Pat uploads the bundle, sends `m.room_key_bundle` over Olm to the guest's device and invites the guest; the guest
/// joins through its app, whose owner's `e2ee.importBundle` reads the bundle through the media endpoints of the
/// generation `OwnerAssembly.bundleMedia` reads from the stored server facts for a guest
/// (`mediaEndpointGeneration(for: .guest)`), and imports its session; the guest's timeline then pages back as the
/// window's does (`PaginationController`). The Mac's `MemoryHomeserver` (`ServerModel`, its guest gate strict for the
/// advertised version) runs on its manual clock; the media upload and download are this test's route, which the model
/// does not serve. That tuwunel serves the legacy download without a token is `GuestServerInteropTests`' fact.
@Suite(.scratchDirectory)
struct GuestHistoryBundleTests {
    /// The bundle Pat shared is downloaded once by the guest's owner, through `GET
    /// /_matrix/media/v3/download/{server}/{id}` without a token where the server advertises v1.11, and through `GET
    /// /_matrix/client/v1/media/download/{server}/{id}` with the guest's token where it advertises v1.12. Its one
    /// session (Pat's, which encrypted both of his messages) is imported with history-bundle provenance, both messages
    /// Pat sent before the invite decrypt in the guest's store, every request with the guest's token is on the spec's
    /// guest list for the advertised version, and the server refused none.
    @Test(arguments: [BundleGeneration.legacy, .authenticated])
    func aHistoryBundleSharedWithAGuestIsReadThroughItsMediaGenerationAndDecryptsThePreInviteMessages(_ generation: BundleGeneration) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        mac.advertise(generation.versions)
        mac.model.setGuestGate(.strict(try GuestTokenRequests.oracle.get(), advertising: generation.advertised))
        let media = BundleMediaStore()
        media.routes.forEach(mac.server.addRoute)
        let guest = try await GuestSeed.signIn(on: mac)
        let pat = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("pat"))
        try await pat.uploadKeys()

        // Act
        let round = try await HistoryBundleRound.run(guest: guest, pat: pat, media: media, advertising: generation.advertised, on: mac)

        // Assert
        #expect(round.uploads == 1)
        #expect(round.bundlesSent == 1)
        #expect(round.downloads == [generation.download(of: round.uploaded, by: guest.model.accessToken)])
        #expect(round.importedSessions == 1)
        #expect(round.bodies == HistoryBundleRound.messages)
        #expect(round.unlisted == [])
        #expect(round.refused == 0)
        #expect(round.ledgerViolations == [])
    }
}

/// The media generation the guest's server gives a guest.
enum BundleGeneration: Sendable, CustomTestStringConvertible {
    /// A server advertising up to v1.11: the legacy endpoints, without a token.
    case legacy
    /// A server advertising v1.12: the authenticated endpoints, with the guest's token.
    case authenticated

    /// What `/versions` advertises.
    var versions: [String] {
        switch self {
        case .legacy: ["v1.1", "v1.2", "v1.10", "v1.11"]
        case .authenticated: ["v1.1", "v1.2", "v1.11", "v1.12"]
        }
    }

    /// The newest of them, the guest list's version.
    var advertised: SpecVersion {
        switch self {
        case .legacy: SpecVersion(major: 1, minor: 11)
        case .authenticated: SpecVersion(major: 1, minor: 12)
        }
    }

    /// The download of the media `uploaded` names that the generation sends for the guest whose token is `token`.
    func download(of uploaded: String, by token: AccessToken) -> MediaDownload {
        switch self {
        case .legacy: MediaDownload(path: "/_matrix/media/v3/download/example.org/\(uploaded)", token: nil)
        case .authenticated: MediaDownload(path: "/_matrix/client/v1/media/download/example.org/\(uploaded)", token: token)
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// One media download the server served: its path and the token it carried, nil for none.
struct MediaDownload: Sendable, Equatable {
    /// The path.
    let path: String
    /// The token.
    let token: AccessToken?
}

/// Media uploads kept and served, as a server's media repository does, which `ServerModel` does not model: `POST
/// /_matrix/media/v3/upload` keeps the bytes under a new media ID of `example.org`, and both generations' download
/// paths serve them, each download recorded with its credential.
final class BundleMediaStore: Sendable {
    /// What the store holds.
    private let state = Mutex(BundleMediaState())

    /// The downloads served, in order.
    var downloads: [MediaDownload] {
        state.withLock { $0.downloads }
    }

    /// The media IDs uploaded, in order.
    var uploaded: [String] {
        state.withLock { $0.order }
    }

    /// The routes: the upload's and the downloads'.
    var routes: [MemoryRoute] {
        [
            MemoryRoute("test.mediaUpload", serving: RequestPattern(.post, "/_matrix/media/v3/upload")) { [self] request, _ in self.serve(request) },
            MemoryRoute("test.mediaDownload", serving: RequestPattern(.get, pathPrefix: "/_matrix/")) { [self] request, _ in self.serve(request) },
        ]
    }

    /// The answer to `request`: an upload kept, a download served, anything else passed on.
    private func serve(_ request: ServerRequest) -> RouteReply {
        if request.method == .post, request.path == "/_matrix/media/v3/upload" {
            let bytes: [UInt8]? =
                switch request.body {
                case .bytes(let bytes): bytes
                case .file(let staged): (try? Data(contentsOf: staged.url)).map { Array($0) }
                case .empty: []
                }
            guard let bytes else {
                return .answer(.response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "unreadable upload")))
            }
            let id = state.withLock { state in
                state.order.append("bundle\(state.order.count + 1)")
                let id = "bundle\(state.order.count)"
                state.files[id] = bytes
                return id
            }
            return .answer(.response(.ok(["content_uri": .string("mxc://example.org/\(id)")])))
        }
        guard request.method == .get else {
            return .pass
        }
        let prefixes = ["/_matrix/media/v3/download/example.org/", "/_matrix/client/v1/media/download/example.org/"]
        guard let prefix = prefixes.first(where: request.path.hasPrefix) else {
            return .pass
        }
        let id = String(request.path.dropFirst(prefix.count))
        let token: AccessToken? =
            switch request.caller {
            case .anonymous, .account: nil
            case .bearer(let token): token
            }
        let bytes = state.withLock { state -> [UInt8]? in
            state.downloads.append(MediaDownload(path: request.path, token: token))
            return state.files[id]
        }
        guard let bytes else {
            return .answer(.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "no such media")))
        }
        return .answer(.response(ServerResponse(status: 200, body: .bytes(bytes, contentType: "application/octet-stream"))))
    }
}

/// What `BundleMediaStore` holds.
private struct BundleMediaState {
    /// The uploaded files by media ID.
    var files: [String: [UInt8]] = [:]
    /// The media IDs in upload order.
    var order: [String] = []
    /// The downloads served.
    var downloads: [MediaDownload] = []
}

/// Pat's history share and invite, the guest's join and import, and what the guest holds then.
struct HistoryBundleRound: Sendable {
    /// What Pat sends before the invite.
    static let messages = ["before the invite, first", "before the invite, second"]

    /// How many uploads the server kept.
    let uploads: Int
    /// The media ID of the first one.
    let uploaded: String
    /// The `m.room_key_bundle` notices Pat sent, one per device.
    let bundlesSent: Int
    /// The downloads the server served.
    let downloads: [MediaDownload]
    /// The guest's sessions with history-bundle provenance.
    let importedSessions: Int
    /// The decrypted bodies of Pat's messages from before the invite in the guest's store, in sending order.
    let bodies: [String?]
    /// The guest-token requests the spec's guest list does not give a guest of the advertised version.
    let unlisted: [String]
    /// The guest requests the server's strict gate refused.
    let refused: Int
    /// The guest Mac's registry ledger's violations.
    let ledgerViolations: [String]

    /// The app owns the guest; Pat makes an encrypted room (shared history, the server's default), sends two messages,
    /// shares the room's history with the guest and invites it; the guest joins through its app, which imports the
    /// bundle, and its timeline pages back to the room's creation.
    static func run(guest seed: GuestSeed, pat: InProcessPeer, media: BundleMediaStore, advertising: SpecVersion, on mac: LifecycleMac) async throws
        -> HistoryBundleRound
    {
        let ran = try await mac.incarnation { life -> HistoryBundleRound in
            let guestApp = try await life.launch(.app)
            try await guestApp.settle(owning: seed.key)
            let guest = OwnedAccount(process: guestApp, key: seed.key, model: seed.model)
            let room = try await pat.createRoom(inviting: [], encrypted: true)
            var sent: [EventId] = []
            for message in messages {
                sent.append(try await pat.send(text: message, in: room))
            }
            try await pat.shareHistory(of: room, with: guest.user)
            try await pat.invite(guest.user, to: room)
            try await guestApp.settle()
            try await guest.join(room)
            try await guestApp.settle()
            try await pageBack(room, of: guest, on: mac)
            try await guestApp.settle()
            var bodies: [String?] = []
            for event in sent {
                bodies.append(try await guest.decryptedBody(of: event))
            }
            let imported = try await guest.read { snapshot throws(StoreFailure) in
                try snapshot.query(BundleSessionCount.historyBundle, SessionProvenanceKind.historyBundle.rawValue).first ?? 0
            }
            let requests = guest.requests(on: mac.server)
            let bundles = await pat.counts.bundlesSent
            try await guestApp.quit()
            return HistoryBundleRound(
                uploads: media.uploaded.count, uploaded: media.uploaded.first ?? "", bundlesSent: bundles, downloads: media.downloads,
                importedSessions: Int(imported), bodies: bodies, unlisted: try GuestTokenRequests.unlisted(requests, advertising: advertising),
                refused: mac.model.guestRequestsRefused, ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// Pages `room`'s main timeline of `account` back through the owner's pagination controller as the window's
    /// timeline does when it opens, until no gap is left (at most ten demands).
    private static func pageBack(_ room: RoomId, of account: OwnedAccount, on mac: LifecycleMac) async throws {
        let owner = try await account.process.owner(of: account.key)
        let controller = owner.paginationController(sender: account.process.environment.network.sender, time: account.process.environment.time)
        for _ in 0..<10 {
            let gaps = try await account.read { snapshot throws(StoreFailure) in try snapshot.query(MainGaps.newestFirst, room.rawValue) }
            guard let newest = gaps.first else {
                return
            }
            let gap = try GapID(newest)
            let target = try VisibleItemTarget(500)
            _ = try await InterruptedUpgrade.tracked("test.pageBack", in: account.process, on: mac) {
                await controller.paginate(.visibleGap(gap, targetVisibleItems: target))
            }
        }
    }
}

/// The guest store's sessions of one provenance.
private enum BundleSessionCount: StoreQuery {
    /// By `inbound_megolm.provenance`.
    case historyBundle

    /// The provenance code.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM inbound_megolm WHERE provenance = ?1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A room's `main` timeline gaps.
private enum MainGaps: StoreQuery {
    /// Newest first, by room ID.
    case newestFirst

    /// The room ID.
    typealias Bindings = String
    /// A gap ID.
    typealias Row = Int64

    /// The SQL: `timeline_sequence.role` 1 is `main` and `timeline_item.kind` 2 a gap.
    var sql: StaticString {
        """
        SELECT ti.gap_id FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        JOIN room_ref AS r ON r.room_nid = ts.room_nid WHERE r.room_id = ?1 AND ts.role = 1 AND ti.kind = 2 ORDER BY ti.order_key DESC
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
