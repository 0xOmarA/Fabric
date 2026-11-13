import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The user's own profile changed on another device while the app runs (B20; defects a10-b20.md 5 and 7), against
/// tuwunel and Synapse. Each change is made straight at the server with the user's own token, as their other device
/// makes it; the oracles are the server's profile and the requests the app's listener saw.
///
/// How the app learns of each change: a new photo (like a new name) is written by the server into the user's member
/// events, which sync brings, so the app reads the profile on that commit; a time zone (`m.tz`) is in no member event
/// and no sync carries it, so the app reads the profile when Settings opens and when the app becomes active, at most
/// once per `OwnProfileReads.activationSpacing`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnProfileElsewhereCapabilityTests {
    /// Another device sets Alice's photo while Account Information is open: the member event the server syncs makes the
    /// app read the profile, the form shows the new photo, and the app fetches that picture.
    @Test(arguments: HomeserverKind.allCases) func photoSetOnAnotherDeviceShowsAndIsFetched(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("Account Information offers Choose Photo…") { form.facts.photoEditable }
            let before = form.facts.photo
            let photo = try await scenario.server.upload(CapabilityPictures.png, contentType: "image/png", as: alice)
            let mark = try await app.listener.logMark()

            // Act
            try await scenario.server.setAvatar(photo, of: alice)
            try await app.settle("the new photo in Account Information") { form.facts.photo?.rawValue == photo }
            let media = photo.split(separator: "/").last.map(String.init) ?? photo
            let listener = app.listener
            try await app.settle("the new photo fetched", untilAsync: {
                ((try? await listener.log(since: mark)) ?? []).contains { $0.path.contains("/media/") && $0.path.hasSuffix(media) }
            })

            // Assert
            let served = try await scenario.server.profile(of: alice.userID, as: alice)
            #expect(before == nil)
            #expect(served.avatar == photo)
            #expect(form.facts.photo?.rawValue == served.avatar)
        }
    }

    /// Another device shares a time zone for Alice while Account Information is open, just after the app read the
    /// profile: the app's activation reaches the account's profile reads and, coming within `activationSpacing` of that
    /// read, sends no request, so the checkbox stays as it was until Settings opens again or a later activation
    /// (`OwnProfileActivationSpacingTests` checks the spacing; advancing the composition's clock by it costs minutes).
    @Test(arguments: HomeserverKind.allCases) func activationRightAfterAReadSendsNothing(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Share my time zone offered, off") { form.facts.shareTimeZone == false }
            let reads = try app.session.settings.ownProfile
            try await scenario.server.setProfileField("m.tz", to: "Pacific/Auckland", of: alice)
            let mark = try await app.listener.logMark()

            // Act
            await app.activate()
            try await app.settle("the activation too soon after a read") { reads.activations.tooSoon == 1 }
            await app.activate()
            try await app.settle("the second activation too soon as well") { reads.activations.tooSoon == 2 }
            let sent = try await Self.profileReads(of: alice, since: mark, app)

            // Assert
            #expect(sent == 0)
            #expect(form.facts.shareTimeZone == false)
            #expect(reads.activations.read == 0)
            #expect(reads.activations.tooSoon == 2)
        }
    }

    /// Another device shares, then removes, Alice's time zone: opening Settings again reads the profile each time, so the
    /// checkbox follows both, without an activation.
    @Test(arguments: HomeserverKind.allCases) func timeZoneChangedOnAnotherDeviceShowsWhenSettingsOpens(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Share my time zone offered, off") { form.facts.shareTimeZone == false }

            // Act
            try await scenario.server.setProfileField("m.tz", to: "Pacific/Auckland", of: alice)
            let reopened = try await app.openAccountInformation()
            try await app.settle("Share my time zone on once Settings opened again") { reopened.facts.shareTimeZone == true }
            try await scenario.server.setProfileField("m.tz", to: nil, of: alice)
            let again = try await app.openAccountInformation()
            try await app.settle("Share my time zone off once Settings opened again") { again.facts.shareTimeZone == false }

            // Assert
            let served = try await scenario.server.profileField("m.tz", of: alice.userID, as: alice)
            #expect(served == nil)
            #expect(again.facts.shareTimeZone == false)
        }
    }

    /// The app's reads of a whole profile (`GET /profile/{userId}`, never one field's path) its listener saw since
    /// `mark`; the test's only user is the one whose profile it reads.
    static func profileReads(of user: TestAccount, since mark: Int, _ app: CapabilityApp) async throws -> Int {
        let prefix = "/_matrix/client/v3/profile/"
        let local = String(user.userID.rawValue.dropFirst().prefix { $0 != ":" })
        return try await app.listener.log(since: mark).filter { entry in
            entry.method == "GET" && entry.path.hasPrefix(prefix) && !entry.path.dropFirst(prefix.count).contains("/")
                && entry.path.contains(local)
        }.count
    }
}
