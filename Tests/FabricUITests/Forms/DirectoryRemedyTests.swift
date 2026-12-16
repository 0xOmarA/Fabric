import AppKit
import FabricAccount
import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestTime
import FabricTestViews
import Synchronization
import Testing

@testable import FabricUI

/// Checks the directory's native refusal and retry affordances.
@MainActor
struct DirectoryRemedyTests {
    /// Retry keeps displayed results and repeats the failed query or cursor while leaving new draft text alone.
    @Test(arguments: [false, true])
    func retryRepeatsTheFailedReadAndKeepsDisplayedRooms(paginated: Bool) async throws {
        // Arrange
        let server = try ServerName("directory.example.org")
        let submitted = DirectoryQuery(text: "projects", server: server)
        let requests = Mutex<[Request]>([])
        let oldRoom = DirectoryPointerTests.room("current")
        let newRoom = DirectoryPointerTests.room("replacement")
        var script = ScriptedRoomGateways.Script()
        script.search = { query, cursor in
            let count = requests.withLock { recorded in
                recorded.append(Request(query: query, cursor: cursor))
                return recorded.count
            }
            switch count {
            case 1: return .page(DirectoryPage(rooms: [oldRoom], nextBatch: "next-page"))
            case 2: return .failed(.connection(.offline))
            default: return .page(DirectoryPage(rooms: [newRoom], nextBatch: nil))
            }
        }
        let model = DirectoryModel(directory: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        model.search(text: submitted.text, server: server)
        await model.settled()
        if paginated {
            model.loadMore()
        } else {
            model.search(text: submitted.text, server: server)
        }
        await model.settled()
        let page = DirectoryPageController(model: model, server: "example.org", placement: .window(CGSize(width: 820, height: 640)))
        let window = DirectoryPointerTests.window(for: page)
        defer { window.close() }
        DirectoryPointerTests.apply(page, in: window)
        let retained = model.state.rooms
        page.searchBox?.text = "unsubmitted draft"

        // Act
        model.join(oldRoom)
        await model.settled()
        DirectoryPointerTests.apply(page, in: window)
        let retry = try #require(TestViews.all(FormWeatherLine.self, in: page.view).first?.button)
        retry.performClick(nil)
        await model.settled()
        DirectoryPointerTests.apply(page, in: window)
        let seen = requests.withLock { $0 }

        // Assert
        let initial = Request(query: submitted, cursor: nil)
        let failed = Request(query: submitted, cursor: paginated ? "next-page" : nil)
        #expect(retained == [oldRoom])
        #expect(seen == [initial, failed, failed])
        #expect(model.state.rooms == (paginated ? [oldRoom, newRoom] : [newRoom]))
        #expect(retry.title == FormsCopy.tryAgain)
        #expect(page.searchBox?.text == "unsubmitted draft")
    }

    /// The server, search and pagination cursor sent to the directory.
    private struct Request: Sendable, Equatable {
        /// The search and selected server.
        let query: DirectoryQuery
        /// The page to repeat, if any.
        let cursor: String?
    }
}
