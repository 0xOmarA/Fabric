import AppKit
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// The people the search panels draw show their photos, as the conversation list and the timeline do (the owner's
/// report of 2026-11-18: no profile pictures in search): each asks the window's photo source for the person's picture,
/// which takes the default avatar's place once decoded.
@MainActor
struct SearchPanelPhotoTests {
    /// Alice's photo.
    static let photo = "mxc:" + "//example.org/alice"
    /// Alice.
    static let alice = try! UserId("@alice:example.org")

    /// Today's panel: a recent photo's sender. Fails if the tile's avatar draws the default avatar alone.
    @Test func aRecentPhotosSenderShowsTheirPhoto() throws {
        // Arrange
        let avatars = SearchPersonPhotoTests.LateAvatars()
        let uri = try MxcUri(Self.photo)
        let picture = SearchPhoto(event: try EventId("$p:example.org"), room: try RoomId("!r:example.org"), sender: SearchSender(user: Self.alice, name: "Alice", photo: uri), media: nil)

        // Act
        let row = SuggestionPhotosView(photos: [picture], pictures: [:], avatars: avatars)
        let asked = avatars.waiting.map(\.uri)
        withExtendedLifetime(row) {}

        // Assert
        #expect(asked == [uri])
    }

    /// The panel behind the switch: a person, a message's sender and a person offered after `from:`. Fails if any of
    /// them draws the default avatar alone.
    @Test func thePanelsPeopleAndSendersShowTheirPhotos() throws {
        // Arrange
        let uri = try MxcUri(Self.photo)
        let person = SearchPerson(user: Self.alice, name: "Alice", photo: uri)
        let preview = SearchMessagePreview(
            event: try EventId("$m:example.org"), room: try RoomId("!r:example.org"), sender: SearchSender(user: Self.alice, name: "Alice", photo: uri),
            context: .room(name: "design", mark: .publicRoom), time: "9:00", body: "budget", marks: ["budget"])
        let rows: [SearchPanelRow] = [.person(person, query: "al"), .message(preview), .value(.from, .person(person))]
        var asked: [[MxcUri]] = []

        // Act
        for row in rows {
            let avatars = SearchPersonPhotoTests.LateAvatars()
            let view = SearchPanelRowView(row, label: { _ in "" }, avatars: avatars)
            asked.append(avatars.waiting.map(\.uri))
            withExtendedLifetime(view) {}
        }

        // Assert
        #expect(asked == [[uri], [uri], [uri]])
    }
}
