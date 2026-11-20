import AppKit
import CoreImage
import FabricComponents
@testable import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
@testable import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// A Mentions row shares the window's photos and changes its picture in place.
@MainActor
struct MentionsPhotoTests {
    /// Mentions draw a kept photo immediately and request a photo for the sender in a later page.
    @Test func theListDrawsKeptAndLatePhotosInPlace() throws {
        // Arrange
        let cachedSender = try UserId("@minnow:example.org")
        let plainSender = try UserId("@gull:example.org")
        let lateSender = try UserId("@tern:example.org")
        let cachedURI = try MxcUri("mxc://example.org/minnow")
        let lateURI = try MxcUri("mxc://example.org/tern")
        let rect = CGRect(x: 0, y: 0, width: 12, height: 12)
        let context = CIContext()
        let cachedImage = try #require(context.createCGImage(CIImage(color: .red).cropped(to: rect), from: rect))
        let lateImage = try #require(context.createCGImage(CIImage(color: .blue).cropped(to: rect), from: rect))
        let kept = KeptPictures()
        kept.keep(cachedImage, for: cachedURI)
        let source = HeldMentionPhotos()
        let windowSource = WindowPeoplePhotos()
        windowSource.use(source)
        let people = TimelinePeoplePhotos(source: windowSource)
        let list = MentionsListViewController(
            scheduler: FrameScheduler(source: HandFrameSource()), locale: Locale(identifier: "en_US"), people: people, keptPictures: kept
        ) { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        defer { window.close() }
        let cached = try Self.row(from: cachedSender, photo: cachedURI, id: "$kept:example.org")
        let plain = try Self.row(from: plainSender, photo: nil, id: "$plain:example.org")
        let late = try Self.row(from: lateSender, photo: lateURI, id: "$earlier:example.org")

        // Act
        list.apply([cached, plain], older: .more("older"), history: .readable, loaded: true)
        let initialRequests = Set(source.waiting.keys)
        list.apply([cached, plain, late], older: .none, history: .readable, loaded: true)
        list.view.layoutSubtreeIfNeeded()
        let keptAvatar = try Self.avatar(at: 0, in: list.table)
        let plainAvatar = try Self.avatar(at: 1, in: list.table)
        let lateAvatar = try Self.avatar(at: 2, in: list.table)
        let initial = [keptAvatar.content, plainAvatar.content, lateAvatar.content]
        source.waiting[lateURI]?(lateImage)

        // Assert
        #expect(initialRequests == [cachedURI])
        #expect(Set(source.waiting.keys) == [cachedURI, lateURI])
        #expect(initial == [.photo(cachedImage), .defaultAvatar(userID: plainSender), .defaultAvatar(userID: lateSender)])
        #expect(try Self.avatar(at: 0, in: list.table) === keptAvatar)
        #expect(try Self.avatar(at: 1, in: list.table) === plainAvatar)
        #expect(try Self.avatar(at: 2, in: list.table) === lateAvatar)
        #expect(keptAvatar.content == .photo(cachedImage))
        #expect(plainAvatar.content == .defaultAvatar(userID: plainSender))
        #expect(lateAvatar.content == .photo(lateImage))
    }

    /// Keyboard and VoiceOver share the configured row's open action after the list changes.
    @Test func openingUsesTheConfiguredEvent() throws {
        // Arrange
        let sender = try UserId("@gull:example.org")
        let first = try Self.row(from: sender, photo: nil, id: "$first:example.org")
        let next = try Self.row(from: sender, photo: nil, id: "$next:example.org")
        var opened: [Destination] = []
        let list = MentionsListViewController(scheduler: FrameScheduler(source: HandFrameSource()), locale: Locale(identifier: "en_US")) {
            opened.append($0)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        defer { window.close() }

        // Act
        list.apply([first], older: .none, history: .readable, loaded: true)
        list.apply([next], older: .none, history: .readable, loaded: true)
        list.view.layoutSubtreeIfNeeded()
        let index = try checkedRow(0, of: list.table.numberOfRows, "the updated mention")
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        list.table.onReturn(index)
        let pressed = row.pressTarget.accessibilityPerformPress()

        // Assert
        #expect(pressed)
        #expect(opened == [next.destination, next.destination])
    }

    /// A fixture row whose sender has the given picture.
    private static func row(from sender: UserId, photo: MxcUri?, id: String) throws -> MentionRow {
        let event = try EventId(id)
        let room = try RoomId("!nest:example.org")
        let header = EventHeader(
            event: event, sender: sender, senderLabel: .named(UserText("A bird")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted, senderAvatar: photo)
        return MentionRow(
            id: event, room: room, roomName: nil, time: "09:00", event: .shown(.undecryptable(header, .sentBeforeThisDevice)),
            destination: .event(try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), room, event, .main))
    }

    /// The live photo view in the table's row.
    private static func avatar(at index: Int, in table: NSTableView) throws -> AvatarView {
        let row = try checkedRow(index, of: table.numberOfRows, "a mention photo row")
        let view = try #require(table.rowView(atRow: row, makeIfNecessary: true) as? RoomListRowView)
        return try #require(view.activityMention?.portrait as? AvatarView)
    }
}

/// An account avatar source that delivers only when the test supplies the image.
@MainActor
private final class HeldMentionPhotos: RoomAvatarImages {
    /// The requests held by photo URI.
    private(set) var waiting: [MxcUri: (CGImage) -> Void] = [:]

    /// Records the request and gives back its token.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        waiting[uri] = deliver
        return MediaInterestToken(value: UInt64(waiting.count))
    }

    /// The test keeps the requests to assert which photos were asked for.
    func release(_ token: MediaInterestToken) {}
}
