import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Create Identity pressed while this Mac's own first identity is still being published (row K11, the owner's build gate).
/// Before, the press queued a second bootstrap behind the silent one; once the first identity was on the server, the
/// second asked for the account password to upload another identity over it, and answering would have replaced it. Now
/// the press waits for the identity this Mac is publishing and, once it is published and held here, ends as done with
/// nothing sent. The order is forced at the proxy: the silent bootstrap's upload reaches tuwunel, its answer is held, the
/// press comes, and only then is the answer let through.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CreateIdentityWaitsCapabilityTests {
    /// The cross-signing upload.
    static let upload = "/_matrix/client/v3/keys/device_signing/upload"

    /// The press while the silent bootstrap's upload waits for its answer ends done, asks no password, uploads nothing
    /// more, and leaves the identity on the server as the silent bootstrap published it.
    @Test func createIdentityPressedWhileThisMacPublishesItsIdentityWaitsAndSendsNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .hold(name: "upload", until: .release))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("the silent bootstrap's upload held at the proxy", untilAsync: {
                ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.upload }
            })
            let actions = try app.session.settings.securityActions
            let stages = try app.session.settings.stages
            let first = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master

            // Act
            await app.act { actions.begin(.bootstrapCrossSigning) }
            try await app.server.timeline.settle()
            let whileHeld = actions.state
            let askedWhileHeld = stages.state
            _ = try await app.listener.release(name: "upload")
            try await app.settle("Create Identity ending") { if case .finished = actions.state { true } else { false } }
            let uploads = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.upload }
            let after = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master

            // Assert
            #expect(first != nil)
            #expect(after == first, "the identity on the server was replaced")
            #expect(whileHeld == .running(.bootstrapCrossSigning), "\(whileHeld)")
            #expect(askedWhileHeld == .idle, "\(askedWhileHeld)")
            #expect(actions.state == .finished(.bootstrapCrossSigning, .completed(.done)), "\(actions.state)")
            #expect(stages.state == .idle, "a password stage was asked: \(stages.state)")
            #expect(uploads.count == 1, "\(uploads.map(\.path))")
        }
    }

    /// The silent bootstrap's answer does not come within the wait's bound (`SecurityGateway.identityWait`): Create
    /// Identity ends saying this Mac is still setting up its keys, in its own sentence that names no recovery, having
    /// asked no password; once the answer comes, the
    /// identity on the server is still the one the silent bootstrap published (its own upload may be sent again after its
    /// request timed out on the app's clock, with the same keys), never a second.
    @Test func createIdentityGivesUpAfterItsBoundAndMakesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .hold(name: "upload", until: .release))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("the silent bootstrap's upload held at the proxy", untilAsync: {
                ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.upload }
            })
            let actions = try app.session.settings.securityActions
            let stages = try app.session.settings.stages
            let first = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master

            // Act
            await app.act { actions.begin(.bootstrapCrossSigning) }
            let waited = try await app.advanceUntil(SecurityGateway.identityWait + .seconds(1), clock: WallVirtual(app: app)) {
                if case .finished = actions.state { true } else { false }
            }
            _ = try await app.listener.release(name: "upload")
            try await app.settle(identity: "this Mac verified by the identity it published") { $0 == .verified }
            let after = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master

            // Assert
            #expect(waited.map { $0 >= SecurityGateway.identityWait } == true, "virtual time waited: \(String(describing: waited))")
            #expect(actions.state == .finished(.bootstrapCrossSigning, .refused(.firstIdentityStillPublishing)), "\(actions.state)")
            #expect(!SecurityCopy.result(.refused(.firstIdentityStillPublishing)).contains("recovery"))
            #expect(stages.state == .idle, "\(stages.state)")
            #expect(first != nil)
            #expect(after == first, "the identity on the server was replaced")
        }
    }

    /// The server answers the silent setup's upload with server errors until the setup has failed six times, so its
    /// next try is a minute or more away (it never gives up, and backs off), and then recovers. Create Identity pressed
    /// then makes the setup try again at once: the identity is published, and the press ends done, within seconds,
    /// having asked no password. Before, the press said "Working…" for its 60 s and gave up while the setup sat out its
    /// backoff (row K11's failure of 2026-11-18 in the gate: no identity within the row's 100 s).
    @Test func createIdentityAfterTheServerRecoversMakesTheWaitingSetupTryAgainAtOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let down = ReplacementResponse(status: 502, body: .json(["errcode": "M_UNKNOWN", "error": "the server is down"]))
            let rule = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .replace(down, forward: .never))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            let failed = { () async -> Int in
                ((try? await app.listener.log(since: mark)) ?? []).count { $0.method == "POST" && $0.path == Self.upload }
            }
            let sixth = try await app.advanceUntil(.seconds(300), clock: WallVirtual(app: app)) { await failed() >= 6 }
            try await app.listener.removeRule(rule)
            let actions = try app.session.settings.securityActions
            let stages = try app.session.settings.stages

            // Act
            await app.act { actions.begin(.bootstrapCrossSigning) }
            let ended = try await app.advanceUntil(.seconds(10), clock: WallVirtual(app: app)) {
                if case .finished = actions.state { true } else { false }
            }
            let published = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master
            let failures = await failed()

            // Assert
            #expect(sixth != nil, "the setup failed \(failures) times")
            #expect(ended != nil, "Create Identity still \(actions.state) after 10 s of the app's time")
            #expect(actions.state == .finished(.bootstrapCrossSigning, .completed(.done)), "\(actions.state)")
            #expect(published != nil)
            #expect(stages.state == .idle, "\(stages.state)")
        }
    }

    /// Settings' This Mac row while the silent bootstrap's upload waits for its answer says the identity is being set up,
    /// with the progress mark and no Create Identity; past the bound (`IdentityOperations.publishingWait`) it is the
    /// identity state's own row again, with its controls; once the answer comes and the identity is published, the row
    /// says this Mac is verified, with no press.
    @Test func theThisMacRowSaysTheIdentityIsBeingSetUpWhileItPublishes() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .hold(name: "upload", until: .release))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("the silent bootstrap's upload held at the proxy", untilAsync: {
                ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.upload }
            })

            // Act
            try await app.settle("This Mac says its identity is being set up") { Self.row(app).line == SecurityPaneCopy.settingUpIdentity }
            let whilePublishing = Self.row(app)
            let waited = try await app.advanceUntil(IdentityOperations.publishingWait + .seconds(1), clock: WallVirtual(app: app)) {
                Self.row(app).line != SecurityPaneCopy.settingUpIdentity
            }
            let pastTheBound = Self.row(app)
            let plain = EncryptionRows.thisMac(try app.securityOverview()?.publishing(.none))
            _ = try await app.listener.release(name: "upload")
            try await app.settle(identity: "this Mac verified by the identity it published") { $0 == .verified }
            try await app.settle("This Mac says it is verified") { Self.row(app).line == PrivacyCopy.macVerified }
            let published = Self.row(app)

            // Assert
            #expect(whilePublishing.busy && whilePublishing.button == nil && whilePublishing.link == nil, "\(whilePublishing)")
            #expect(waited.map { $0 >= IdentityOperations.publishingWait } == true, "virtual time waited: \(String(describing: waited))")
            #expect(pastTheBound == plain && !pastTheBound.busy, "\(pastTheBound)")
            #expect(!published.busy, "\(published)")
        }
    }

    /// Create Identity on an account whose first identity another of its devices published, which this Mac does not hold:
    /// nothing is sent, and the strip says that device created the identity (not "changed": nothing was changed).
    @Test func createIdentityAfterAnotherDeviceCreatedTheIdentitySaysCreated() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            _ = try await phone.publishIdentity()
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("this Mac reads an identity it does not hold") { (try? app.securityOverview())??.recoveryReadiness == .identityNotHeld }
            let actions = try app.session.settings.securityActions
            let mark = try await app.listener.logMark()

            // Act
            await app.act { actions.begin(.bootstrapCrossSigning) }
            try await app.settle("Create Identity ending") { if case .finished = actions.state { true } else { false } }
            let uploads = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.upload }

            // Assert
            #expect(actions.state == .finished(.bootstrapCrossSigning, .refused(.identityCreatedElsewhere)), "\(actions.state)")
            #expect(SecurityCopy.result(.refused(.identityCreatedElsewhere)).contains("created your identity"))
            #expect(uploads.isEmpty, "\(uploads.map(\.path))")
        }
    }

    /// Settings' This Mac row as the account's overview reads now.
    static func row(_ app: CapabilityApp) -> EncryptionRow {
        EncryptionRows.thisMac((try? app.securityOverview()) ?? nil)
    }
}
