import FabricAPI
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// Where a guest's history bundle bytes come from (EI 1.30, 1.36): the owner's `LocatorBundleMedia` reads the bundle
/// through the media endpoints of the generation its stored server facts give a guest (legacy below v1.12,
/// `GuestAcquisitionTests` of FabricRuntimeTests), through the production `RequestCoordinator` of the app's runtime
/// environment, in process on a `LifecycleMac` whose `MemoryHomeserver` serves both downloads. That tuwunel serves the
/// legacy read without a token is `GuestServerInteropTests`' fact.
@Suite(.scratchDirectory)
struct GuestBundleMediaTests {
    /// On the legacy generation the bundle is read through `GET /_matrix/media/v3/download/{serverName}/{mediaId}`
    /// without a token; on the authenticated one through `GET /_matrix/client/v1/media/download/{serverName}/{mediaId}`
    /// with the guest's token. Both return the served bytes.
    @Test func aGuestsBundleIsReadTokenlessOnTheLegacyGenerationAndWithItsTokenOnTheAuthenticatedOne() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let downloads = BundleDownloads()
        mac.server.addRoute(downloads.route)
        let guest = try await GuestSeed.signIn(on: mac)
        let uri = try MxcUri("mxc://example.org/bundle")

        // Act
        let round = try await BundleMediaRound.run(uri, guest: guest, on: mac)

        // Assert
        #expect(round.legacy == BundleDownloads.bytes)
        #expect(round.authenticated == BundleDownloads.bytes)
        #expect(downloads.seen == [
            BundleDownload(path: "/_matrix/media/v3/download/example.org/bundle", tokenless: true),
            BundleDownload(path: "/_matrix/client/v1/media/download/example.org/bundle", tokenless: false),
        ])
        #expect(round.ledgerViolations == [])
    }
}

/// The two reads of the bundle.
struct BundleMediaRound: Sendable {
    /// The bytes the legacy generation read.
    let legacy: [UInt8]
    /// The bytes the authenticated generation read.
    let authenticated: [UInt8]
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Reads `uri` as the guest's owner reads a bundle, once per generation, through the app's coordinator.
    static func run(_ uri: MxcUri, guest: GuestSeed, on mac: LifecycleMac) async throws -> BundleMediaRound {
        let ran = try await mac.incarnation { life -> BundleMediaRound in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let staging = mac.paths.account(guest.key).stagingFolder
            let transfers = app.environment.network.transfers
            let legacy = LocatorBundleMedia(transfers: transfers, scope: .account(guest.key), staging: staging) { .legacy }
            let authenticated = LocatorBundleMedia(transfers: transfers, scope: .account(guest.key), staging: staging) { .authenticated }
            let legacyBytes = try await legacy.ciphertext(of: uri, trace: TraceID.random())
            let authenticatedBytes = try await authenticated.ciphertext(of: uri, trace: TraceID.random())
            await app.quit()
            return BundleMediaRound(legacy: legacyBytes, authenticated: authenticatedBytes, ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }
}

/// One media download the server served.
struct BundleDownload: Sendable, Equatable {
    /// Its path.
    let path: String
    /// Whether it carried no credential.
    let tokenless: Bool
}

/// The two media downloads, which the model does not serve, as a server serves them: the bundle's bytes, and a record
/// of how each was asked for.
final class BundleDownloads: Sendable {
    /// The bundle file's bytes.
    static let bytes: [UInt8] = Array("a history bundle's ciphertext".utf8)

    /// The downloads served, in order.
    private let served = Mutex<[BundleDownload]>([])

    /// The downloads served so far.
    var seen: [BundleDownload] {
        served.withLock { $0 }
    }

    /// The route: both generations' download paths.
    var route: MemoryRoute {
        MemoryRoute("test.bundleDownloads", serving: RequestPattern(.get, pathPrefix: "/_matrix/")) { [self] request, _ in
            guard request.path.hasPrefix("/_matrix/media/v3/download/") || request.path.hasPrefix("/_matrix/client/v1/media/download/") else {
                return .pass
            }
            let tokenless: Bool =
                switch request.caller {
                case .anonymous: true
                case .account, .bearer: false
                }
            self.served.withLock { $0.append(BundleDownload(path: request.path, tokenless: tokenless)) }
            return .answer(.response(ServerResponse(status: 200, body: .bytes(Self.bytes, contentType: "application/octet-stream"))))
        }
    }
}
