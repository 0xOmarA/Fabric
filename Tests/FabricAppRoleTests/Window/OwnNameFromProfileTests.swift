import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The account's own name and photo are the server profile's, never a room's nickname or member photo (3.19, 3.3.4):
/// until a read of the profile loads, the account shows its Matrix ID and its monogram, whatever its own member events
/// state; a read that failed for a passing reason is asked again at 2 s, 4 s, 8 s (`OwnProfileReads`), and the name and
/// photo it loads are the account's. The member events only tell the follower to read the profile again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnNameFromProfileTests {
    /// The own profile path.
    static let profilePath = "/_matrix/client/v3/profile/@me:fabric.test"
    /// The room the own member event is in.
    static let room = "!room0:fabric.test"
    /// The photo the own member event names, a room's member photo.
    static let nicknamePhoto = "mxc://fabric.test/nickname-photo"
    /// The profile's photo.
    static let profilePhoto = "mxc://fabric.test/profile-photo"
    /// The photo of the profile read the rename's read replaces.
    static let olderPhoto = "mxc://fabric.test/older-photo"
    /// The photo of the read after the rename.
    static let newerPhoto = "mxc://fabric.test/newer-photo"

    /// The profile's answer naming "Noor Haddad" with `photo`.
    static func profile(photo: String) -> String {
        #"{"displayname":"Noor Haddad","avatar_url":"\#(photo)"}"#
    }

    /// The profile read fails (503) while the own member event names "Noor" with a member photo: the account has no
    /// name and no photo, never the nickname; a retry waits on the clock, and the one at 2 s loads the profile, whose
    /// name and photo the account then shows.
    @Test
    func aNicknameNeverStandsInWhileTheProfileReadFails() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.me, "Noor", avatar: Self.nicknamePhoto, in: try RoomId(Self.room), of: account.key)
            scene.transport.answer(.get, Self.profilePath, status: 503, body: #"{"errcode":"M_UNKNOWN","error":"busy"}"#)
        }
        let session = open.session
        await open.scene.settle { open.scene.transport.count(.get, Self.profilePath) >= 1 }
        _ = await open.scene.rest()
        let whileFailing = (session.ownName, session.ownPhoto)
        try #require(session.settings.ownProfile.retryPending, "the failed profile read left no retry waiting on the clock")

        // Act
        open.scene.transport.answer(
            .get, Self.profilePath, status: 200, body: Self.profile(photo: Self.profilePhoto))
        await open.scene.time.advance(by: .seconds(2))
        await open.scene.settle { session.ownName != nil }
        let loaded = (session.ownName, session.ownPhoto)
        await open.close()

        // Assert
        #expect(whileFailing.0 == nil)
        #expect(whileFailing.1 == nil)
        #expect(loaded.0 == UserText("Noor Haddad"))
        #expect(loaded.1 == (try MxcUri(Self.profilePhoto)))
    }

    /// The first profile read is held at the server while the own member event names "Noor" with a member photo, and a
    /// rename of that member event arrives meanwhile: nothing names the account until the profile answers, and the
    /// read after the rename, the newest, gives the name and photo the account keeps.
    @Test
    func aNicknameNeverStandsInWhileTheProfileReadIsUnderWay() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.me, "Noor", avatar: Self.nicknamePhoto, in: try RoomId(Self.room), of: account.key)
            scene.transport.hold(.get, Self.profilePath)
        }
        let session = open.session
        await open.scene.transport.waitForRequests(1, .get, prefix: Self.profilePath)
        await open.waitUntilOwned()
        try await AccountPolicyCompositionTests.renameOwnMemberEvent(of: open, to: "Noor again")
        _ = await open.scene.rest()
        let whileHeld = (session.ownName, session.ownPhoto)

        // Act
        open.scene.transport.answerOnce(
            .get, Self.profilePath, status: 200, body: Self.profile(photo: Self.olderPhoto))
        open.scene.transport.answerOnce(
            .get, Self.profilePath, status: 200, body: Self.profile(photo: Self.newerPhoto))
        await open.scene.settle { open.scene.transport.count(.get, Self.profilePath) >= 2 && session.ownName != nil }
        _ = await open.scene.rest()
        let loaded = (session.ownName, session.ownPhoto)
        await open.close()

        // Assert
        #expect(whileHeld.0 == nil)
        #expect(whileHeld.1 == nil)
        #expect(loaded.0 == UserText("Noor Haddad"))
        #expect(loaded.1 == (try MxcUri(Self.newerPhoto)))
    }
}
