import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// Search draws a person's conversation as the sidebar does: the person's default avatar from their user ID at once, and
/// their photo in its place once it is decoded, also when it arrives after the row was drawn (the review of
/// 2026-11-17: search never showed a person's photo where the sidebar showed it).
@MainActor
struct SearchPersonPhotoTests {
    /// An avatar source that keeps each subscription and delivers when the test says, as a decode that finishes later.
    final class LateAvatars: RoomAvatarImages {
        /// The deliveries waiting, by the photo they asked for.
        private(set) var waiting: [(uri: MxcUri, deliver: (CGImage) -> Void)] = []
        /// The pictures already available to the window.
        var kept: [MxcUri: CGImage] = [:]

        /// Returns an already decoded picture.
        func keptPhoto(_ uri: MxcUri) -> CGImage? {
            kept[uri]
        }

        /// Records the subscription; delivers nothing yet.
        func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
            waiting.append((uri, deliver))
            return MediaInterestToken(value: UInt64(waiting.count))
        }

        /// Nothing to release.
        func release(_ token: MediaInterestToken) {}

        /// Delivers `image` to every subscription.
        func deliver(_ image: CGImage) {
            for entry in waiting {
                entry.deliver(image)
            }
        }
    }

    /// Alice's photo.
    static let photo = "mxc:" + "//example.org/alice"

    /// Two different filter conversations can have the same visible name.
    static func filterConversation(_ id: String) throws -> SearchConversation {
        SearchConversation(
            room: try RoomId("!\(id):example.org"), name: "Nest", mark: .person(try UserId("@\(id):example.org")), line: .members(2),
            membership: .joined, encrypted: true, photo: try MxcUri("mxc://example.org/\(id)"))
    }

    /// Alice's conversation with her photo.
    static func conversation() throws -> SearchConversation {
        SearchConversation(
            room: try RoomId("!alice:example.org"), name: "Alice Chen", mark: .person(try UserId("@alice:example.org")), line: .members(2),
            membership: .joined, encrypted: true, photo: try MxcUri(photo))
    }

    /// Every avatar under `view`.
    static func avatars(in view: NSView) -> [AvatarView] {
        view.subviews.flatMap { subview in [subview as? AvatarView].compactMap(\.self) + avatars(in: subview) }
    }

    /// A matching conversation in the search panel draws Alice's default
    /// avatar first and her photo once it arrives late, from the photo her member event names.
    @Test func searchShowsAPersonsPhotoWhenItArrives() throws {
        // Arrange
        let source = LateAvatars()
        let image = try RoomListAvatarTests.image()
        let conversation = try Self.conversation()
        let alice = AvatarContent.defaultAvatar(userID: try UserId("@alice:example.org"))
        let panel = SearchPanelView()
        panel.frame = CGRect(x: 0, y: 0, width: 720, height: 300)
        panel.avatars = source

        // Act
        panel.show(SearchPanelContent(chips: [], sections: [SearchPanelSection(header: nil, rows: [.conversation(conversation, query: "ali")])], footer: false), selection: .none)
        let before = Self.avatars(in: panel).map(\.content)
        source.deliver(image)
        let after = Self.avatars(in: panel).map(\.content)

        // Assert
        #expect(source.waiting.map(\.uri.rawValue) == [Self.photo])
        #expect(before.contains(alice), "\(before)")
        #expect(after.contains(.photo(image)), "the search panel drew \(after)")
    }
}
