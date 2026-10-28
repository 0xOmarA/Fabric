import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Media captions (`instant_messaging.md` 355 to 389): `body` is a caption when `filename` is present and differs from
/// it, its `formatted_body` then applies to the caption, and clients must render the caption with the media, preferring
/// the formatted form. The timeline item carries it from the shown revision.
@MainActor
@Suite(.scratchDirectory)
struct MediaCaptionTests {
    /// The room.
    static let room = try! RoomId("!captions:example.org")

    /// An image whose `filename` differs from its `body` carries the body as its caption.
    @Test func imageWithFilenameAndDifferentBodyCarriesCaption() async throws {
        // Arrange
        let store = try await Self.store(
            Hoisted.literal1)

        // Act
        let media = await Self.media(in: store)

        // Assert
        #expect(media?.caption?.document == RichContent.document(plainBody: "our dog at the beach"))
        #expect(media?.media.filename == "dog.jpg")
    }

    /// A caption with a `formatted_body` shows the formatted form.
    @Test func formattedCaptionIsPreferred() async throws {
        // Arrange
        let store = try await Self.store(
            Hoisted.literal2
        )

        // Act
        let media = await Self.media(in: store)

        // Assert
        #expect(media?.caption?.document == RichContent.document(html: "<strong>our</strong> dog"))
        #expect(media?.caption?.document != RichContent.document(plainBody: "our dog"))
    }

    /// A `body` equal to the `filename` is the file's name, not a caption.
    @Test func bodyEqualToFilenameIsNoCaption() async throws {
        // Arrange
        let store = try await Self.store(Hoisted.literal3)

        // Act
        let media = await Self.media(in: store)

        // Assert
        #expect(media != nil)
        #expect(media?.caption == nil)
        #expect(media?.body == UserText("dog.jpg"))
    }

    /// Without a `filename`, the `body` is the file's name.
    @Test func missingFilenameMeansBodyIsTheName() async throws {
        // Arrange
        let store = try await Self.store(Hoisted.literal4)

        // Act
        let media = await Self.media(in: store)

        // Assert
        #expect(media != nil)
        #expect(media?.caption == nil)
        #expect(media?.body == UserText("report.pdf"))
    }

    /// An edit of the caption shows the new caption.
    @Test func editedCaptionShowsTheNewCaption() async throws {
        // Arrange
        let store = try await Self.store(Hoisted.literal5)
        try await store.sync([
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.alice,
                content: Hoisted.literal6,
                at: 1_700_000_200_000)
        ])

        // Act
        let media = await Self.media(in: store)

        // Assert
        #expect(media?.caption?.document == RichContent.document(plainBody: "our good dog"))
    }

    /// A store with Alice's media message `$media` of `content`.
    static func store(_ content: String) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Captions", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$media", in: room, from: PresentationStore.alice, content: content, at: 1_700_000_100_000)])
        return store
    }

    /// The media item of `$media`, read through a timeline; releases the store.
    static func media(in store: PresentationStore) async -> MediaItem? {
        let timeline = await TimelineProbe.open(store, room: room)
        let media = timeline.content(of: "$media")?.mediaItem
        await store.release()
        return media
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum Hoisted {
    /// A fixture text.
    static let literal1 = #"{"msgtype":"m.image","body":"our dog at the beach","filename":"dog.jpg","url":"mxc://example.org/dog"}"#
    /// A fixture text.
    static let literal2 = #"{"msgtype":"m.image","body":"our dog","format":"org.matrix.custom.html","formatted_body":"<strong>our</strong> dog","filename":"dog.jpg","url":"mxc://example.org/dog"}"#
    /// A fixture text.
    static let literal3 = #"{"msgtype":"m.image","body":"dog.jpg","filename":"dog.jpg","url":"mxc://example.org/dog"}"#
    /// A fixture text.
    static let literal4 = #"{"msgtype":"m.file","body":"report.pdf","url":"mxc://example.org/report"}"#
    /// A fixture text.
    static let literal5 = #"{"msgtype":"m.image","body":"our dog","filename":"dog.jpg","url":"mxc://example.org/dog"}"#
    /// A fixture text.
    static let literal6 = #"{"msgtype":"m.image","body":"* our good dog","filename":"dog.jpg","url":"mxc://example.org/dog","m.new_content":{"msgtype":"m.image","body":"our good dog","filename":"dog.jpg","url":"mxc://example.org/dog"},"m.relates_to":{"rel_type":"m.replace","event_id":"$media"}}"#
}
