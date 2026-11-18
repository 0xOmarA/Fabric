import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
@testable import FabricTextLayout
import FabricTestScratchTesting
@testable import FabricSync
@testable import FabricUI
import Foundation
import Testing

/// A mention pill names its person as this Mac knows them, never by the text its sender wrapped the link in (DESIGN.md
/// "Pills", the hostile-input audit's A7; owner report R14: a mention showed the person's Matrix ID until one of their
/// own messages was shown).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionPillNamesTests {
    /// The room.
    nonisolated static let room = try! RoomId("!pills:example.org")

    /// Alice's message mentions Dana, whom this Mac knows only from a page of history, and Erin, whom it knows nothing
    /// of, both under the link text "@Alice (IT)", which reads like another person's name. Neither sent a message the
    /// window shows. Dana's pill reads "@Dana Scully", Erin's "@erin", her localpart without the server, and no pill
    /// reads the sender's text.
    @Test func aPillNamesItsPersonAsThisMacKnowsThemNeverByTheSendersText() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Pills", members: [ListsStore.alice])
        try await store.seeMember(#"{"membership":"join","displayname":"Dana Scully"}"#, of: try UserId("@dana:example.org"), in: Self.room, at: 1_700_000_050_000)
        try await store.sync([
            ListsMessage("$pills", in: Self.room, from: ListsStore.alice, type: "m.room.message", content: Hoisted.message, at: 1_700_000_100_000)
        ])
        let window = TimelineWindow(store: store)

        // Act
        let model = await window.show(Self.room)
        _ = await window.settle(model)
        let document = window.timeline.displayed.compactMap { row -> RichDocument? in
            if case .message(let message) = row.content, message.header.event.rawValue == "$pills" { message.document } else { nil }
        }.first
        let names = window.textLayout.names
        window.close()
        await store.release()
        let request = LayoutRequest(
            document: try #require(document), width: try LayoutWidth(points: 600), style: .standard, names: names, details: .allCollapsed)
        let prepared = TextLayoutEngine.preparedText(for: request)
        let pills = prepared.interactiveRegions.filter { if case .mention = $0.target { true } else { false } }.map { prepared.text(in: $0.range) }

        // Assert
        #expect(pills == ["@Dana Scully", "@erin"])
        #expect(!prepared.attributedString.string.contains("Alice (IT)"))
    }
}

/// The message of this file's test, whose links hold `//`, kept outside the test body.
private enum Hoisted {
    /// Alice's message: two person pills whose link text reads "@Alice (IT)".
    static let message = #"""
        {"msgtype":"m.text","body":"@Alice (IT) @Alice (IT)","format":"org.matrix.custom.html",\#
        "formatted_body":"<a href=\"https://matrix.to/#/@dana:example.org\">@Alice (IT)</a> <a href=\"https://matrix.to/#/@erin:example.org\">@Alice (IT)</a>"}
        """#
}
