import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import ImageIO
import Testing

/// Room › Room Info's photo as the production window composes it (R055, R184; `m.room.avatar.yaml`; DESIGN 3.18's
/// Change Name and Photo): the shown account's `RoomSettingsEditing` stages the chosen image, the owner uploads its
/// plaintext to a created media ID and writes `m.room.avatar` with that `url` and the image's `info`; Remove writes the
/// event with empty content and uploads nothing; an account below the event's state level is refused before anything is
/// staged or queued. Weaker oracle: the homeserver's answers are scripted as a spec-following server sends them.
///
/// No wait has a clock or a time limit: a test waits for the account's ownership or, once the change was queued, for the
/// write on the wire (`firstWrite(under:)`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomPhotoCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// The room's `m.room.avatar` state path.
    static let avatarPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.avatar/"
    /// `POST /_matrix/media/v1/create`.
    static let createPath = "/_matrix/media/v1/create"
    /// Where every upload to a created ID starts.
    static let uploadPrefix = "/_matrix/media/v3/upload/"
    /// The media ID the server creates.
    static let created = "mxc://fabric.test/photo1"
    /// Power levels that give the account the 50 every state event needs.
    static let admin = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":50}}"#)

    /// Choosing an 8 by 6 PNG in a room whose power levels give the account the state level: one media ID is created, the upload carries the image's plaintext (it decodes as that
    /// image), and `m.room.avatar` names the created ID with the PNG's type, the uploaded size and its pixel size.
    @Test func changePhotoThroughRoomSettingsSetsTheRoomAvatar() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.admin]]) { scene, _ in
            scene.transport.answer(.post, Self.createPath, status: 200, body: #"{"content_uri":"\#(Self.created)"}"#)
            scene.transport.answer(.put, pathPrefix: Self.uploadPrefix, status: 200, body: #"{"content_uri":"\#(Self.created)"}"#)
            scene.transport.answer(.put, Self.avatarPath, status: 200, body: #"{"event_id":"$avatar:fabric.test"}"#)
        }
        await open.waitUntilOwned()
        let photo = try Self.png()

        // Act
        let outcome = await open.session.surface.forms.settings.apply(.photo(RoomPhotoChoice(file: photo)), in: Self.room)
        let write = outcome == .applied ? await open.scene.transport.firstWrite(under: Self.avatarPath) : nil
        let uploads = open.scene.transport.requests(.put, under: Self.uploadPrefix)
        let creates = open.scene.transport.count(.post, Self.createPath)
        await open.close()

        // Assert
        #expect(outcome == .applied)
        #expect(creates == 1)
        #expect(uploads.count == 1)
        let uploaded = try #require(uploads.first?.body)
        #expect(Self.pixelSize(of: uploaded) == [8, 6])
        #expect(write?.method == .put)
        #expect(write?.seen.json == Self.avatar(size: uploaded.count))
    }

    /// Remove, in a room whose power levels give the account the state level, writes `m.room.avatar` with content
    /// exactly `{}`: no media ID is created and nothing is uploaded.
    @Test func removePhotoThroughRoomSettingsWritesEmptyContent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.admin]]) { scene, _ in
            scene.transport.answer(.put, Self.avatarPath, status: 200, body: #"{"event_id":"$avatar:fabric.test"}"#)
        }
        await open.waitUntilOwned()

        // Act
        let settings = open.session.surface.forms.settings
        let outcome = await open.scene.settled { await settings.apply(.removePhoto, in: Self.room) }
        let write = outcome == .applied ? await open.scene.transport.firstWrite(under: Self.avatarPath) : nil
        let creates = open.scene.transport.count(.post, Self.createPath)
        await open.close()

        // Assert
        #expect(outcome == .applied)
        #expect(write?.seen.body == Array("{}".utf8))
        #expect(creates == 0)
    }

    /// The room's power levels need 50 for state and give the account 0: choosing a photo and removing it are both
    /// refused with the level the account lacks, and nothing is staged, queued or sent.
    @Test func photoBelowStateLevelIsRefusedBeforeQueueing() async throws {
        // Arrange
        let power = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":0}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [power]])
        await open.waitUntilOwned()
        let photo = try Self.png()
        let staging = StoreLocation(root: open.scene.paths, account: open.account.key).paths.staging
        let stagedBefore = Self.files(in: staging)

        // Act
        let set = await open.session.surface.forms.settings.apply(.photo(RoomPhotoChoice(file: photo)), in: Self.room)
        let removed = await open.session.surface.forms.settings.apply(.removePhoto, in: Self.room)
        let photos = try await open.scene.intentStates(SetRoomPhotoKind.id.rawValue, of: open.account.key)
        let writes = try await open.scene.intentStates(SetStateKind.id.rawValue, of: open.account.key)
        let stagedAfter = Self.files(in: staging)
        await open.close()

        // Assert
        let refusal = RoomSettingOutcome.refused(.notPermitted(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.avatar"), level: 50))))
        #expect(set == refusal)
        #expect(removed == refusal)
        #expect(photos.isEmpty)
        #expect(writes.isEmpty)
        #expect(stagedAfter == stagedBefore)
    }

    /// The `m.room.avatar` content naming the created ID with a PNG of `size` bytes, 8 by 6 pixels.
    static func avatar(size: Int) -> JSONValue? {
        let text = #"{"url":"\#(created)","info":{"mimetype":"image/png","size":\#(size),"w":8,"h":6}}"#
        return try? JSONDocument.parse(Array(text.utf8)).root.value()
    }

    /// An 8 by 6 opaque PNG.
    static let pngBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAGCAYAAAD+Bd/7AAAAEklEQVR4nGMwSjnxHx9mGAoKAJ6TcXHmuvUcAAAAAElFTkSuQmCC")

    /// The 8 by 6 PNG written into a scratch folder.
    static func png() throws -> URL {
        let url = try TestScratch.newFolder(named: "photo").appending(path: "photo.png", directoryHint: .notDirectory)
        try #require(pngBytes).write(to: url)
        return url
    }

    /// The pixel size of the image `bytes` decode as; empty when they are not an image.
    static func pixelSize(of bytes: [UInt8]) -> [Int] {
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return []
        }
        return [image.width, image.height]
    }

    /// The names of the files in `folder`, sorted; none when it does not exist.
    static func files(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }
}
