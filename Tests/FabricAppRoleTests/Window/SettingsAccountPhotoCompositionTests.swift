import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Settings' account row draws the account's own photo (the owner's R6, 2026-11-17; row K15): the row in the left bar
/// above Add Account… showed the account's generated picture whatever the profile held. It draws the photo the account's
/// profile names (`AccountSession.ownPhoto`) once its thumbnail arrived, and the generated picture only while there is
/// none.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsAccountPhotoCompositionTests {
    /// The own profile path.
    static let profilePath = "/_matrix/client/v3/profile/@me:fabric.test"
    /// The profile's photo.
    static let photo = "mxc://fabric.test/my-photo"

    /// The profile names a photo and the server has its thumbnail: Settings' account row draws that photo, not the
    /// account's generated picture.
    @Test func theAccountRowDrawsTheAccountsPhoto() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Noor Haddad","avatar_url":"\#(Self.photo)"}"#)
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/my-photo", status: 200, bytes: EmoteEditCompositionTests.png)
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/my-photo", status: 200, bytes: EmoteEditCompositionTests.png)
        }
        await open.waitUntilOwned()
        let session = open.session
        await open.scene.settle { session.ownPhoto != nil }

        // Act
        open.window.openSettings(.notifications)
        let controller = try #require(open.window.settings)
        let list = controller.columns.list
        list.refresh()
        let key = open.account.key
        await open.scene.settle {
            if case .photo = list.drawnPicture(of: key) { true } else { false }
        }
        let drawn = list.drawnPicture(of: key)
        await open.close()

        // Assert
        #expect(session.ownPhoto == (try MxcUri(Self.photo)))
        if case .photo = drawn {
        } else {
            Issue.record("the account row draws \(String(describing: drawn)), not the account's photo")
        }
    }

    /// The profile names no photo: the account row draws the account's generated picture.
    @Test func anAccountWithoutAPhotoDrawsItsGeneratedPicture() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Noor Haddad"}"#)
        }
        await open.waitUntilOwned()
        let session = open.session
        await open.scene.settle { session.ownName != nil }

        // Act
        open.window.openSettings(.notifications)
        let controller = try #require(open.window.settings)
        let list = controller.columns.list
        list.refresh()
        _ = await open.scene.rest()
        let drawn = list.drawnPicture(of: open.account.key)
        await open.close()

        // Assert
        #expect(drawn == .defaultAvatar(userID: AppScene.me))
    }
}
