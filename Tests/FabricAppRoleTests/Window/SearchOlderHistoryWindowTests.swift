import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A search for a word only an older message holds, while the conversation's older history is not yet on this Mac (C-399,
/// lead 2026-11-24): the conversation holds its newest messages below a gap, as a first sync leaves it before the history
/// sync brings the rest. Search covers what is on this Mac (the owner's report 7 of 2026-11-22: no search on the server),
/// so the page finds nothing yet and says how far back it searched and that older messages are still downloading, never
/// only "Nothing turned up"; it asks the server nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchOlderHistoryWindowTests {
    /// The conversation.
    static let room = try! RoomId("!room0:fabric.test")

    /// The note names the limit: "Searched back to … Older messages are still downloading.", and no request reaches the
    /// server's search. Fails if the page said only "Nothing turned up", or asked the server.
    @Test func aConversationWhoseOlderHistoryIsNotHereSaysSo() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engines = try SeamResultsPageWindowTests.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 1, time: time, search: engines, attention: .standIn(SuiteAttention(.idle))) { scene, account in
            let newest = (0..<20).map { index in
                SceneMessage.text("$newest\(index):fabric.test", in: Self.room, body: "filler line \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
            }
            try await scene.sync(newest, in: account.key, history: .gapAbove("before-newest"))
        }
        await open.waitUntilOwned()
        let messages = open.session.surface.messageSearch
        for _ in 0..<120 {
            if await messages.answering == .searchFile { break }
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
        }
        let field = open.window.searchField

        // Act
        await open.scene.settled {
            SearchWindowTests.type("zebrawood", into: field)
            _ = field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        let page = try #require(open.window.search?.page)
        await open.scene.settle { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        let cards = page.cards.count
        let note = page.note.accessibilityLabel() ?? ""
        let asked = open.scene.transport.count(.post, "/_matrix/client/v3/search")
        await open.close()

        // Assert
        #expect(cards == 0)
        #expect(note.contains("Searched back to") && note.contains("Older messages are still downloading"), "\(note)")
        #expect(asked == 0)
    }
}
