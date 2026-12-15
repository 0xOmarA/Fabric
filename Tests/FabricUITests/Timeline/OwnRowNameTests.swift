import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import FabricWork
import Foundation
import Testing

/// The row of a message this device sent is named by its transaction for life (DC 12.6), so it is one row from the
/// moment it is queued; everything that finds a row by the event's ID finds it through one translation
/// (`TimelineItem.answers(to:)`), and a row that arrives on screen draws its text in its first frame.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnRowNameTests {
    /// After a send, the row keeps its transaction's name, and every way of finding a row by the event's ID finds it:
    /// the list's position of it (jumps from search, a notification or a permalink scroll to it, and the read position
    /// and Show Original look it up), its top on screen, its message menu (the hover bar's More actions and a thread's
    /// root menu), its row view (where a command's picker opens), the event an action on it targets (react, edit,
    /// delete, reply), Reply in Thread, the Seen by row, the hover bar's reactions and the menu's "Delivered" row.
    @Test func everyLookupByTheEventFindsTheRowNamedByItsTransaction() async throws {
        // Arrange
        let rig = try await SendRig.make()
        _ = try await rig.send(order: .answerFirst)
        let byEvent = TimelineRowID.item(.event(rig.event))
        let timeline = rig.window.timeline

        // Act
        let item = try #require(TimelineItem.row(byEvent, in: timeline.displayed))
        let index = timeline.index(of: byEvent)
        let named = timeline.displayed.firstIndex { $0.id == .item(.outgoing(rig.transaction)) }
        let scrolled = timeline.scrollToTop(of: byEvent)
        rig.window.layout()
        let showsTop = timeline.showsTop(of: byEvent)
        let menu = timeline.messageMenu(of: byEvent)
        let view = timeline.shownRowView(of: byEvent)
        let threadReply = TimelineRowAction.threadReply(on: item, in: .main)
        let seen = MessageMenuReceipts.seenEvent(of: item)
        let cells = HoverBarCells.cells(for: item, context: timeline.rowContext, recents: ["👍"]).cells
        let delivery = MessageMenuReceipts.delivery(of: item, times: .current, today: timeline.rowContext.today)
        await rig.close()

        // Assert
        #expect(item.id == .item(.outgoing(rig.transaction)))
        #expect(item.shownEvent == rig.event)
        #expect(index != nil && index == named)
        #expect(scrolled && showsTop)
        #expect(menu != nil)
        #expect(view != nil)
        #expect(threadReply != .withheld)
        #expect(seen == rig.event)
        #expect(cells.contains(.emoji("👍")), "the hover bar offers no reaction on the sent message: \(cells)")
        #expect(delivery?.title.hasPrefix("Delivered") == true, "the menu's delivery row: \(String(describing: delivery?.title))")
    }

    /// The name lives with the store's link: a list opened again over the same store (a relaunch, another
    /// conversation and back) names the row by its transaction from the start; an own message the store holds no link
    /// for (sent from another device, or before this device signed in) is named by its event ID and never renamed.
    @Test func theNameComesFromTheStoresLinkAndAnotherDevicesMessageKeepsItsEventName() async throws {
        // Arrange
        let rig = try await SendRig.make()
        _ = try await rig.send(order: .eventFirst)
        let other = try EventId("$from-another-device")
        try await rig.store.sync([
            ListsMessage(other.rawValue, in: SendKeepsRowsTests.room, from: ListsStore.me, body: "from the phone", at: SendKeepsRowsTests.now.milliseconds + 1_000)
        ])
        await rig.window.run { rig.window.timeline.displayed.contains { $0.shownEvent == other } }
        let window = TimelineWindow(store: rig.store)

        // Act
        let model = window.model(of: SendKeepsRowsTests.room)
        window.timeline.show(model, history: window.pagination)
        await window.run { window.timeline.displayed.contains { $0.shownEvent == other } }
        let reopened = window.timeline.displayed.map(\.id)
        window.close()
        await rig.close()

        // Assert
        #expect(reopened.contains(.item(.outgoing(rig.transaction))))
        #expect(!reopened.contains(.item(.event(rig.event))))
        #expect(reopened.contains(.item(.event(other))))
    }

    /// A message from someone else arriving while the list is at its end draws its text in the first frame its row
    /// shows, and no other row is remade, configured again or drawn differently.
    @Test func anArrivingMessageDrawsItsTextInItsFirstFrame() async throws {
        // Arrange
        let rig = try await SendRig.make()
        let arriving = try EventId("$arriving")
        let layoutJobs = rig.window.timeline.statistics.layoutJobs

        // Act
        try await rig.store.sync([
            ListsMessage(arriving.rawValue, in: SendKeepsRowsTests.room, from: ListsStore.alice, body: "a new message from Alice", at: SendKeepsRowsTests.now.milliseconds)
        ])
        var textless = 0
        rig.alsoExempt = [.item(.event(arriving))]
        let moment = await rig.drive(
            "arrival", watching: arriving, until: { rig.window.timeline.displayed.contains { $0.shownEvent == arriving } },
            report: { textless += $0 ? 0 : 1 })
        let shown = rig.window.timeline.displayed.contains { $0.shownEvent == arriving }
        let extraJobs = rig.window.timeline.statistics.layoutJobs - layoutJobs
        await rig.close()

        // Assert
        #expect(shown)
        #expect(extraJobs == 0, "the read should already have prepared the arriving text for its first frame")
        #expect(textless == 0, "frames in which the arriving row showed no text: \(textless)")
        #expect(moment.findings.isEmpty, "\(moment)")
    }

    /// The account's remedies for unreadable messages read again while the list shows only readable messages (the
    /// window reads them from the account's security overview whenever it changes, after the rows): no row on screen
    /// is configured again, measured again or drawn differently, since no shown row says a remedy. Found 2026-11-18: a
    /// frame whose rows had not changed measured and configured every shown row again when the remedies or the
    /// intro's facts changed (the arrival guard's one failure in a whole window-test run, every row "configured
    /// again" in a frame before the arrival was applied).
    @Test func newRemediesForUnreadableMessagesTouchNoReadableRow() async throws {
        // Arrange
        let rig = try await SendRig.make()
        let remedies = UndecryptableRemedies(thisMac: .verified, keyStorage: true)

        // Act
        rig.window.timeline.undecryptableRemedies = remedies
        let moment = await rig.drive("new remedies") { rig.window.timeline.rowContext.remedies == remedies }
        await rig.close()

        // Assert
        #expect(moment.frames > 0)
        #expect(moment.findings.isEmpty, "\(moment)")
    }
}
