import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Set Up Recovery pressed right after a new account's sign-in, as first run's Keep Your Messages Safe offers it, before
/// the silent bootstrap has published the account's cross-signing identity (the design suite's recovery template failed
/// there with `crossSigningKeysNotHeld` in some runs). The silent bootstrap starts only once this device's keys are
/// published (`CrossSigningDriver`), and identity operations run one at a time, so a Set Up Recovery pressed after the
/// bootstrap started queues behind it; the race is before. The order is forced there: the proxy holds this device's
/// `POST /keys/upload` until Set Up Recovery has been pressed. Recovery waits for the identity, with a bound, instead of
/// ending at once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoverySetupAfterSignInCapabilityTests {
    /// This device's key upload, which the bootstrap waits for.
    static let keysUpload = "/_matrix/client/v3/keys/upload"

    /// Alice signs in on a new account; this device's key upload is held at the proxy, so no bootstrap has started; she
    /// presses Set Up Recovery; only then is the upload let through. Recovery waits for the identity it protects and then makes the recovery key. Without the
    /// wait it ended `crossSigningKeysNotHeld` the moment it was pressed.
    @Test func setUpRecoveryPressedBeforeTheIdentityIsPublishedWaitsForItAndMakesTheKey() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.keysUpload, method: .post), .hold(name: "keys", until: .release))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await Self.settleHeld(app, since: mark)
            let actions = try app.session.settings.securityActions

            // Act
            await app.act { actions.begin(.setUpRecovery(.randomKey)) }
            try await app.server.timeline.settle()
            let whileHeld = actions.state
            _ = try await app.listener.release(name: "keys")
            try await app.settle("Set Up Recovery ending") {
                if case .finished = actions.state { true } else { false }
            }

            // Assert
            #expect(whileHeld == .running(.setUpRecovery(.randomKey)))
            guard case .finished(_, .completed(.recoveryKeyCreated(.some))) = actions.state else {
                Issue.record("Set Up Recovery ended \(actions.state)")
                return
            }
        }
    }

    /// The key upload stays held, so the identity is never published: after the wait's bound (`SecurityGateway.identityWait`) Set Up Recovery gives up,
    /// says this Mac is still setting up the keys recovery protects, and has written nothing to secret storage.
    @Test func setUpRecoveryGivesUpAfterItsBoundWhenTheIdentityNeverArrivesAndWritesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.keysUpload, method: .post), .hold(name: "keys", until: .release))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await Self.settleHeld(app, since: mark)
            let actions = try app.session.settings.securityActions

            // Act
            await app.act { actions.begin(.setUpRecovery(.randomKey)) }
            let waited = try await app.advanceUntil(SecurityGateway.identityWait + .seconds(1), clock: WallVirtual(app: app)) {
                if case .finished = actions.state { true } else { false }
            }
            let secretWrites = try await app.listener.log(since: mark).filter { entry in
                entry.method == "PUT"
                    && ["/account_data/m.secret_storage", "/account_data/m.cross_signing", "/account_data/m.megolm_backup"].contains { entry.path.contains($0) }
            }
            _ = try await app.listener.release(name: "keys")

            // Assert
            #expect(waited.map { $0 >= SecurityGateway.identityWait } == true, "virtual time waited: \(String(describing: waited))")
            #expect(actions.state == .finished(.setUpRecovery(.randomKey), .refused(.identityStillPublishing)), "\(actions.state)")
            #expect(secretWrites.isEmpty, "\(secretWrites.map(\.path))")
        }
    }

    /// Settles until this device's key upload reached the proxy, where it is held.
    static func settleHeld(_ app: CapabilityApp, since mark: Int) async throws {
        try await app.settle("the key upload held at the proxy", untilAsync: {
            ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.keysUpload }
        })
    }
}
