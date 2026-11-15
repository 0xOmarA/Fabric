import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The Mentions list's end line over the window's own store (DESIGN.md 3.5.6): a list with no mentions recorded on this
/// Mac never shows "No Mentions" while the server may still hold older ones; it says they are loading until the server
/// answers, and "No Mentions" comes only once the server has nothing older. A failed request says so and waits for Try
/// Again, which asks again. A server without the list leaves the list as it was before it could load older mentions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsEndLineTests {
    /// The server's answer held back: the list is the end line alone, saying older mentions are loading; once the
    /// server has none, "No Mentions" shows.
    @Test func anEmptyListLooksFinalOnlyOnceTheServerHasNothingOlder() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 }

        // Act
        let waiting = (empty: list.showsEmptyState, rows: list.table.numberOfRows, line: list.endCell?.line.stringValue)
        server.answer(.stored(OlderMentionsPage(reported: 0, added: 0, next: .end)))
        await open.scene.settle { list.older == .none }
        let ended = (empty: list.showsEmptyState, line: list.endLine)
        host.close()
        await open.close()

        // Assert
        #expect(waiting.empty == false && waiting.rows == 1 && waiting.line == "Loading older mentions…")
        #expect(ended.empty && ended.line == "No older mentions.")
    }

    /// A failed request shows its line and Try Again, and asks nothing more by itself; pressing Try Again asks again.
    @Test func aFailedRequestWaitsForTryAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 }
        server.answer(.notOwned)
        await open.scene.settle { list.older.isFailed && list.endCell?.retry.isHidden == false }

        // Act
        let failed = (asked: server.asked, line: list.endCell?.line.stringValue, empty: list.showsEmptyState)
        list.endCell?.retry.performClick(nil)
        await open.scene.settle { server.asked == 2 }
        let retried = server.asked
        server.answer(.stored(OlderMentionsPage(reported: 0, added: 0, next: .end)))
        await open.scene.settle { list.older == .none }
        host.close()
        await open.close()

        // Assert
        #expect(failed.asked == 1 && failed.line == "Older mentions couldn't be loaded from the server." && !failed.empty)
        #expect(retried == 2)
    }

    /// A server without the notifications list: the list ends where it ended before it could load older mentions,
    /// "No Mentions" with no end line, and nothing more is asked or said.
    @Test func aServerWithoutTheListEndsTheListAsBefore() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 }

        // Act
        server.answer(.failed(.unsupported))
        await open.scene.settle { list.older == .unsupported }
        list.view.layoutSubtreeIfNeeded()
        await open.scene.settle { true }
        let ended = (empty: list.showsEmptyState, rows: list.table.numberOfRows, line: list.endLine, cell: list.endCell, asked: server.asked)
        host.close()
        await open.close()

        // Assert
        #expect(ended.empty)
        #expect(ended.rows == 0)
        #expect(ended.line == nil && ended.cell == nil)
        #expect(ended.asked == 1)
    }

    /// A Mentions list of the window's account asking `server`, in a window of its own that is never ordered on screen.
    static func host(over open: OpenWindow, asking server: HeldOlderMentions) -> (MentionsListViewController, NSWindow) {
        let surface = open.session.surface
        let list = MentionsListViewController(scheduler: open.window.scheduler, locale: Locale(identifier: "en_US")) { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 320, height: 600))
        list.show(
            MentionsListModel(
                own: OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key), rooms: .every,
                reader: surface.readers, feed: surface.feed, scheduler: open.window.scheduler,
                formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US")), older: server))
        return (list, window)
    }
}

/// A server whose answers the test gives one at a time: each request waits until `answer(_:)`.
final class HeldOlderMentions: OlderMentionsRequesting {
    /// The requests made, and those waiting for an answer.
    private let state = Mutex<(asked: Int, waiting: [CheckedContinuation<OlderMentionsResult, Never>])>((0, []))

    /// The requests made so far.
    var asked: Int {
        state.withLock { $0.asked }
    }

    /// Answers the oldest waiting request with `result`.
    func answer(_ result: OlderMentionsResult) {
        let waiter = state.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() }
        waiter?.resume(returning: result)
    }

    /// Waits for the test's answer.
    func olderMentions(from token: String?) async -> OlderMentionsResult {
        await withCheckedContinuation { continuation in
            state.withLock { state in
                state.asked += 1
                state.waiting.append(continuation)
            }
        }
    }
}
