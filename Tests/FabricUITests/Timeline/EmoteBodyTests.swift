import FabricCore
import FabricRichText
import FabricSync
import FabricTextLayout
import FabricUI
import Testing

@testable import FabricPresentation

/// A continuation keeps the actor in its action line when the same row learns the sender's name.
@MainActor
struct EmoteBodyTests {
    /// Shaping, copying and measured height use the same displayed text and action role.
    @Test func preparingAnActionKeepsItsActorAndStyleWhenTheNameArrives() throws {
        // Arrange
        let actor = try UserId("@tern:example.org")
        let event = try EventId("$emote")
        let key = TimelineKey(account: ListsStore.account, room: try RoomId("!actions:example.org"), thread: .main)
        let width = try LayoutWidth(points: 320)
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .transcript(textSize: .standard, appearance: .light))
        let waiting = Self.item(event: event, actor: actor, label: .userId(actor))
        let named = Self.item(event: event, actor: actor, label: .named(UserText("Tern")))

        // Act
        let beforeHeight = layout.prepareNow(try #require(layout.textRow(for: waiting, width: width)), in: key)
        let before = try #require(layout.preparedText(of: waiting, in: key, width: width))
        let afterHeight = layout.prepareNow(try #require(layout.textRow(for: named, width: width)), in: key)
        let after = try #require(layout.preparedText(of: named, in: key, width: width))

        // Assert
        let font = InlineCodeMessageTextTests.FontSignature(FabricFont.font(.messageEmote))
        let first = try #require(after.lines.first)
        #expect(before.text(in: before.fullRange) == "@tern:example.org waves to the room")
        #expect(after.text(in: after.fullRange) == "Tern waves to the room")
        #expect(InlineCodeMessageTextTests.visibleFonts(in: first).values.allSatisfy { $0 == font })
        #expect(InlineCodeMessageTextTests.visibleFonts(in: first)[0] == font)
        #expect(beforeHeight == 22.5 && afterHeight == 22.5)
    }

    /// The same message row, with either the user ID or the known display name.
    private static func item(event: EventId, actor: UserId, label: SenderLabel) -> TimelineItem {
        let header = EventHeader(
            event: event, sender: actor, senderLabel: label, authorship: .others, timestamp: ServerInstant(milliseconds: 0), time: "",
            edit: .unedited, reactions: [], thread: .none, authenticity: .notEncrypted)
        let message = MessageItem(
            header: header, style: .emote, document: RichContent.document(plainBody: "waves to the room"),
            mentions: DocumentMentions(users: [], room: .absent), reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(message), placement: RowPlacement(run: .continuation))
    }
}
