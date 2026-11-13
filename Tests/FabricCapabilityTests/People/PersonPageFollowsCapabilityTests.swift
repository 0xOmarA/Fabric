import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A person page that is open follows what the person changes about themselves on their own device, against tuwunel
/// and Synapse: a new name or photo reaches the app as their member event through sync, and the page reads their profile
/// again and shows it; a time zone reaches no sync, so an activation reads it, at most once per
/// `OwnProfileActivationSpacing.interval`. The oracles are the server's profile and the photo the page asks for.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PersonPageFollowsCapabilityTests {
    /// Alice has Bob's page open in the profile panel. Bob renames himself and sets a photo from nio: the page shows
    /// the name and asks for the photo the server's profile now names, without being opened again.
    @Test(arguments: HomeserverKind.allCases) func openPersonPageFollowsANameAndPhotoSetOnTheirDevice(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Robert")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let opened = try await app.openProfile(of: bob.user)
            let window = try app.window
            let photo = try await scenario.server.upload(CapabilityPictures.png, contentType: "image/png", as: bob.account)

            // Act
            try await bob.setDisplayName("Robert Ross")
            try await bob.setAvatar(photo)
            try await app.settle("the open page names Bob anew and asks for his new photo") {
                window.details.panel?.content.name == "Robert Ross" && window.statistics.profilePhotos.map(\.rawValue).contains(photo)
            }
            let reads = window.details.personWatch?.reads

            // Assert
            let served = try await scenario.server.profile(of: bob.user, as: alice)
            #expect(opened.name == "Robert")
            #expect(window.details.panel?.content.name == served.displayName)
            #expect(served.avatar == photo)
            #expect((reads?.memberChanges ?? 0) >= 1)
        }
    }

    /// Alice has Bob's page open and the app becomes active right after the page read his profile: the watch hears the
    /// activation and, too soon after that read, sends no request.
    @Test(arguments: HomeserverKind.allCases) func activationRightAfterThePageReadSendsNothing(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Robert")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.openProfile(of: bob.user)
            let window = try app.window
            try await app.settle("the page's watch started") { window.details.personWatch != nil }
            let watch = try #require(window.details.personWatch)
            let mark = try await app.listener.logMark()

            // Act
            await app.activate()
            try await app.settle("the activation too soon after the page's read") { watch.reads.activationsTooSoon == 1 }
            let sent = try await app.listener.log(since: mark).filter { entry in
                entry.method == "GET" && entry.path.hasPrefix("/_matrix/client/v3/profile/") && entry.path.contains("bob")
            }.count

            // Assert
            #expect(sent == 0)
            #expect(watch.reads.activations == 0)
        }
    }
}
