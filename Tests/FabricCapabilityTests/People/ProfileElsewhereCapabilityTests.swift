import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The own profile changed from another session of the same person, through the app as it ships (R094; DESIGN 3.24.2,
/// 3.13.13): a photo set elsewhere reaches the member events the server syncs, and the app reads the profile again and
/// fetches the picture; a time zone shared elsewhere makes no member event, and shows once Settings opens on the
/// account again. The oracles are tuwunel's profile and member state as Bob reads them, and the app's requests.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileElsewhereCapabilityTests {
    /// With Account Information open, another session of Alice's uploads a picture and sets it as her photo: Bob reads it
    /// in her member event, and the app's photo names it and its picture is requested from the server.
    @Test func photoSetElsewhereIsReadAndFetched() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the profile read") { form.facts.displayName.isEmpty == false || form.facts.photoEditable }
            let mark = try await app.listener.logMark()
            let picture = CapabilityPictures.png

            // Act
            let uri = try await scenario.server.upload(picture, contentType: "image/png", as: alice)
            try await scenario.server.setProfileField("avatar_url", to: uri, of: alice)
            try await app.settle("the photo set elsewhere in Account Information") { form.facts.photo?.rawValue == uri }
            let mediaID = String(uri.split(separator: "/").last ?? "")
            try await app.settle("the picture asked for", untilAsync: {
                (try? await app.listener.log(since: mark))?.contains { $0.path.contains("/media/") && $0.path.hasSuffix(mediaID) } == true
            })
            let atBob = try await scenario.server.member(alice.userID, in: room, as: bob.account)

            // Assert
            #expect(atBob.avatar == uri)
            #expect(form.facts.photo?.rawValue == uri)
        }
    }

    /// Another session of Alice's shares her time zone (`m.tz`) while Settings is open: no member event carries it, so
    /// the app shows it once Settings opens on the account again, and Share my time zone is on.
    @Test func timeZoneSharedElsewhereShowsWhenSettingsOpensAgain() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            _ = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Share my time zone offered and off") { form.facts.shareTimeZone == false }

            // Act
            try await scenario.server.setProfileField("m.tz", to: "Pacific/Auckland", of: alice)
            let sharedAtBob = try await scenario.server.profileField("m.tz", of: alice.userID, as: bob.account)
            _ = try await app.openAccountInformation()
            try await app.settle("Share my time zone on") { form.facts.shareTimeZone == true }

            // Assert
            #expect(sharedAtBob == "Pacific/Auckland")
            #expect(form.facts.shareTimeZone == true)
            #expect(form.facts.failures.isEmpty)
        }
    }
}
