import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Display names and avatars through the app as it ships (PLAN W15.2; trace row CAP-display-names-avatars): the Name
/// field of Settings › Account Information sets the user's name, and the timeline of the composed window names and
/// pictures other people by their member events, against tuwunel and a nio Bob. The oracles are tuwunel's profile and
/// member state and the member events nio receives.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DisplayNameAvatarCapabilityTests {
    /// Alice types a new name into Account Information's Name field and commits it: tuwunel's profile and her member
    /// event in the shared room carry it, and nio's sync brings Bob her member event with it. Bob then sets a new name
    /// and photo from nio and writes: Alice's open timeline names his new message by the new name and draws the photo
    /// tuwunel's member state names.
    @Test func displayNameSetInSettingsReachesNioAndTuwunelAndNiosNameAndAvatarShowInTheTimeline() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the name field offered") { form.facts.nameEditable }

            // Act
            await app.perform(.setName("Ada Byron"), on: form)
            try await app.settle("the new name in Account Information") { form.facts.displayName == "Ada Byron" }
            let photo = try await scenario.server.upload(CapabilityPictures.png, contentType: "image/png", as: bob.account)
            try await bob.setDisplayName("Robert Ross")
            try await bob.setAvatar(photo)
            let message = try await bob.sendText("New name, new face", to: room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownHeader(of: message)) != nil }
            let header = try app.shownHeader(of: message)

            // Assert
            let profile = try await scenario.server.profile(of: alice.userID, as: alice)
            let aliceMember = try await scenario.server.member(alice.userID, in: room, as: bob.account)
            let aliceAtNio = try await bob.memberEvents(of: alice.userID, in: room).last
            let bobMember = try await scenario.server.member(bob.user, in: room, as: alice)
            #expect(profile.displayName == "Ada Byron")
            #expect(aliceMember.displayName == "Ada Byron")
            #expect(aliceAtNio?.displayName == "Ada Byron")
            #expect(aliceAtNio?.membership == "join")
            #expect(bobMember.displayName == "Robert Ross")
            #expect(bobMember.avatar == photo)
            #expect(header?.senderLabel == .named(UserText("Robert Ross")))
            #expect(header?.senderAvatar?.rawValue == bobMember.avatar)
        }
    }
}
