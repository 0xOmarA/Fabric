import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Profiles through the app as it ships (PLAN W15.2; trace row CAP-profiles): the user's own profile in Settings ›
/// Account Information and another person's in the profile panel of the composed window, against tuwunel and nio. The
/// oracle is the profile tuwunel serves (`GET /profile/{userId}`), read straight at the server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileCapabilityTests {
    /// Alice named herself in another client before signing in: Account Information shows that name, the one tuwunel
    /// serves. She renames herself in that other client: the form follows to the new name tuwunel then serves.
    @Test func ownProfileInSettingsIsTuwunelsAndFollowsARenameElsewhere() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await scenario.server.setDisplayName("Ada", of: alice)
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the own name in Account Information") { form.facts.displayName != alice.userID.rawValue }
            let first = form.facts.displayName
            let served = try await scenario.server.profile(of: alice.userID, as: alice)

            // Act
            try await scenario.server.setDisplayName("Ada Lovelace", of: alice)
            try await app.settle("the rename in Account Information") { form.facts.displayName != first }
            let renamed = form.facts.displayName

            // Assert
            let servedAfter = try await scenario.server.profile(of: alice.userID, as: alice)
            #expect(first == served.displayName)
            #expect(first == "Ada")
            #expect(renamed == servedAfter.displayName)
            #expect(renamed == "Ada Lovelace")
        }
    }

    /// Bob set his name and photo from nio: Alice opens his profile as a user link does, and the person page names him
    /// as tuwunel's profile does, under his user ID, and asks for the photo tuwunel's profile names.
    @Test func othersProfileInThePersonPageIsTuwunels() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let photo = try await scenario.server.upload(CapabilityPictures.png, contentType: "image/png", as: bob.account)
            try await bob.setDisplayName("Robert Ross")
            try await bob.setAvatar(photo)
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let page = try await app.openProfile(of: bob.user)
            try await app.settle("the person page's photo asked for") { (try? app.window.statistics.profilePhotos.isEmpty) == false }
            let asked = try app.window.statistics.profilePhotos.map(\.rawValue)

            // Assert
            let served = try await scenario.server.profile(of: bob.user, as: alice)
            #expect(page.name == served.displayName)
            #expect(page.name == "Robert Ross")
            #expect(page.userID == bob.user.rawValue)
            #expect(asked == [served.avatar].compactMap(\.self))
            #expect(asked == [photo])
        }
    }
}

/// Pictures a capability test uploads.
enum CapabilityPictures {
    /// A 1 by 1 pixel opaque PNG.
    static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()
}
