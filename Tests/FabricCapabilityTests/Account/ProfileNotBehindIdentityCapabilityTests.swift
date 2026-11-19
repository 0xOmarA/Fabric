import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A profile edit never waits behind this Mac's identity (row K11, the owner's "Settings shows no profile picture"):
/// the identity's upload at sign-in that the server keeps refusing, or that waits for the person (a sign-in by SSO whose
/// upload asks for authentication), heads the account-security lane, and the name and the picture saved in Settings ›
/// Account Information used to wait behind it in that lane with no word, so nothing reached the server. They run in a
/// lane of their own now (`LaneKey.profile`). The oracle is tuwunel's profile, read while the identity's upload is
/// still refused or held at the proxy.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileNotBehindIdentityCapabilityTests {
    /// The cross-signing upload of this Mac's identity.
    static let upload = "/_matrix/client/v3/keys/device_signing/upload"

    /// The server answers every upload of this Mac's identity 502, as K11's proxy does: the identity operation keeps
    /// retrying at the head of its lane. A new name and a new picture saved in Account Information meanwhile reach
    /// tuwunel's profile, and the identity is still not on the server.
    @Test func aNameAndAPictureSavedWhileTheServerRefusesThisMacsIdentityReachTheServer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let refusal = ReplacementResponse(status: 502, body: .json(["errcode": "M_UNKNOWN", "error": "injected"]))
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .replace(refusal, forward: .never))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("this Mac's identity upload refused at the proxy", untilAsync: {
                ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.upload }
            })
            let form = try await app.openAccountInformation()
            try await app.settle("the name field and the photo menu offered") { form.facts.nameEditable && form.facts.photoEditable }
            app.files.picture = try DisplayNameAvatarCapabilityTests.pictureFile()

            // Act
            await app.perform(.setName("Ada Byron"), on: form)
            try await app.settle("the new name on the server", untilAsync: {
                (try? await scenario.server.profile(of: alice.userID, as: alice))?.displayName == "Ada Byron"
            })
            try await DisplayNameAvatarCapabilityTests.choosePhoto(in: form, app: app)
            let uploading = try await DisplayNameAvatarCapabilityTests.savePhoto(in: form, app: app)
            let profile = try await scenario.server.profile(of: alice.userID, as: alice)
            let identity = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master

            // Assert
            #expect(identity == nil, "the identity reached the server, so nothing was in front of the profile")
            #expect(profile.displayName == "Ada Byron")
            #expect(uploading)
            #expect(profile.avatar != nil, "the picture never reached the server: \(form.facts.failures)")
            #expect(form.facts.failures.isEmpty, "\(form.facts.failures)")
        }
    }

    /// The server answers every upload of this Mac's identity 502: renaming this Mac in Settings › Devices meanwhile
    /// renames it at tuwunel, and the identity is still not on the server (device renames have a lane of their own).
    @Test func aDeviceRenamedWhileTheServerRefusesThisMacsIdentityIsRenamedAtTheServer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let refusal = ReplacementResponse(status: 502, body: .json(["errcode": "M_UNKNOWN", "error": "injected"]))
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .replace(refusal, forward: .never))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("this Mac's identity upload refused at the proxy", untilAsync: {
                ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.upload }
            })
            let mac = try app.device
            let pane = try await app.devicesPane()

            // Act
            await app.act { pane.rename(mac, to: "Work Mac") }
            try await app.settle("the rename read back") { pane.state.notice == .renamed }
            let renamed = try await scenario.server.namedDevices(of: alice).first { $0.id == mac }
            let identity = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).master

            // Assert
            #expect(identity == nil, "the identity reached the server, so nothing was in front of the rename")
            #expect(renamed?.name == "Work Mac", "\(String(describing: renamed))")
        }
    }

    /// This Mac's identity upload is held at the proxy, waiting for its answer, as one waiting for the person would wait:
    /// a picture saved meanwhile reaches tuwunel's profile before the held upload is let through.
    @Test func aPictureSavedWhileThisMacsIdentityUploadWaitsReachesTheServerFirst() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .hold(name: "identity", until: .release))
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("this Mac's identity upload held at the proxy", untilAsync: {
                ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "POST" && $0.path == Self.upload }
            })
            let form = try await app.openAccountInformation()
            try await app.settle("the photo menu offered") { form.facts.photoEditable }
            app.files.picture = try DisplayNameAvatarCapabilityTests.pictureFile()

            // Act
            try await DisplayNameAvatarCapabilityTests.choosePhoto(in: form, app: app)
            let uploading = try await DisplayNameAvatarCapabilityTests.savePhoto(in: form, app: app)
            let whileHeld = try await scenario.server.profile(of: alice.userID, as: alice)
            _ = try await app.listener.release(name: "identity")

            // Assert
            #expect(uploading)
            #expect(whileHeld.avatar != nil, "the picture waited behind the held identity upload: \(form.facts.failures)")
            #expect(form.facts.failures.isEmpty, "\(form.facts.failures)")
        }
    }
}
