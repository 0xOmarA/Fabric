import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

/// The account's own name and photo while the server's profile is unread (3.19): the name and photo the user's own
/// member events state stand in until a read of the profile loads. Before the fix a read that failed at launch left the
/// rail's account button and the account and profile menus without a name or photo, though every conversation showed
/// the person's name and photo from those member events.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnNameFallbackTests {
    /// The own profile path.
    static let profilePath = "/_matrix/client/v3/profile/@me:fabric.test"

    /// The server answers the profile read with a 503; the user's own member event in a joined room names them "Noor
    /// Haddad" with a photo: once the read failed, the session shows that name and photo.
    @Test func theStoredNameAndPhotoShowWhileTheProfileReadFails() async throws {
        // Arrange
        let photo = "mxc://fabric.test/noor"
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.me, "Noor Haddad", avatar: photo, in: try RoomId("!room0:fabric.test"), of: account.key)
            scene.transport.answer(.get, Self.profilePath, status: 503, body: #"{"errcode":"M_UNKNOWN","error":"busy"}"#)
        }
        let session = open.session

        // Act
        await open.scene.settle { open.scene.transport.count(.get, Self.profilePath) >= 1 }
        _ = await open.scene.rest()
        let name = session.ownName
        let shownPhoto = session.ownPhoto
        let reads = open.scene.transport.count(.get, Self.profilePath)
        await open.close()

        // Assert
        #expect(name == UserText("Noor Haddad"))
        #expect(shownPhoto == (try MxcUri(photo)))
        #expect(reads >= 1)
    }

    /// Once a read of the profile loads, its name replaces the stored one.
    @Test func aLoadedProfileReplacesTheStoredName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.me, "Noor Haddad", in: try RoomId("!room0:fabric.test"), of: account.key)
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Noor H."}"#)
        }
        let session = open.session

        // Act
        await open.scene.settle { session.ownName == UserText("Noor H.") }
        let name = session.ownName
        await open.close()

        // Assert
        #expect(name == UserText("Noor H."))
    }
}
