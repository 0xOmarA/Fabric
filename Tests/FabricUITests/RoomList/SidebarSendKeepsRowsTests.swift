import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// What a send does to the conversation list (owner 2026-11-17: the app flickered on every send): the conversation's
/// own row takes its new preview and time (and its new place, when the list is in activity order), and no other row
/// is remade, configured again or drawn differently in any frame; the selection stays on the conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarSendKeepsRowsTests {
    /// The conversation sent into, the sixth of ten, selected as the shown conversation is: every other row keeps its
    /// view, its configuration and its pixels in every frame until its row shows the message. The probe's rows are one
    /// identity per table row, section headers included, so each rectangle is its own row's.
    @Test func ownMessageMovesItsConversationAndTouchesNoOtherRow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await RoomListReorderTests.tenRooms(in: store)
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms.count == 10 && window.scheduler.state == .paused }
        let sent = window.shownRooms[4]
        window.list.select(sent)
        await window.run { window.scheduler.state == .paused }
        let probe = Self.probe(of: window)
        let start = probe.shot()
        let initial = window.list.displayed.first { $0.id == sent }

        // Act
        try await store.sync([ListsMessage("$sent", in: sent, from: ListsStore.me, body: "after", at: 1_700_000_100_000 + 2_000_000)])
        var before = start
        var findings: [String] = []
        var frames = 0
        let shows = { window.list.displayed.first { $0.id == sent } != initial }
        while frames < 40, !(shows() && window.scheduler.state == .paused) {
            await window.frames.untilRunning()
            window.frames.refresh()
            window.window.layoutIfNeeded()
            frames += 1
            let after = probe.shot()
            let found = probe.changes(from: before, to: after, exempt: [AnyHashable(sent)])
            if !found.isEmpty, let folder = ProcessInfo.processInfo.environment["SEND_PROBE_DUMP"] {
                try? before.png?.write(to: URL(fileURLWithPath: "\(folder)/sidebar-\(frames)-a.png"))
                try? after.png?.write(to: URL(fileURLWithPath: "\(folder)/sidebar-\(frames)-b.png"))
            }
            findings += found.map { "frame \(frames): \($0)" }
            before = after
        }
        let selected = window.list.room(atRow: window.list.table.selectedRow)
        window.close()
        await store.release()

        // Assert
        #expect(shows())
        #expect(selected == sent)
        #expect(start.shown.count > 5)
        #expect(findings.isEmpty, "\(findings)")
    }

    /// The DMs view, which lists conversations by their latest activity as the owner's list is: a message sent in the
    /// sixth of ten moves its row to the top, keeping its view and drawing in every frame; the rows it passes move down
    /// by one row and keep their views, configurations and pixels; no row is blank in any frame.
    @Test func ownMessageMovesItsDirectConversationToTheTopAndTouchesNoOtherRow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = try (0..<10).map { try RoomId("!dm\($0):example.org") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Person \($0)", members: [ListsStore.alice]) })
        let direct = rooms.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":[\#(direct)]}"#)
        try await store.sync(rooms.enumerated().map { RoomListReorderTests.message("$d\($0)", in: $1, at: Int64($0)) })
        let window = RoomListWindow(store: store)
        window.model.setFilter(.people)
        await window.run { window.list.scope == .directMessages && window.shownRooms.count == 10 && window.scheduler.state == .paused }
        let sent = window.shownRooms[5]
        window.list.select(sent)
        await window.run { window.scheduler.state == .paused }
        let probe = Self.probe(of: window)
        let start = probe.shot()
        let movedView = start.views[AnyHashable(sent)]

        // Act
        try await store.sync([ListsMessage("$sent", in: sent, from: ListsStore.me, body: "after", at: 1_700_000_100_000 + 2_000_000)])
        var before = start
        var findings: [String] = []
        var frames = 0
        while frames < 40, !(window.shownRooms.first == sent && window.scheduler.state == .paused) {
            await window.frames.untilRunning()
            window.frames.refresh()
            window.window.layoutIfNeeded()
            frames += 1
            let after = probe.shot()
            findings += probe.changes(from: before, to: after, exempt: [AnyHashable(sent)]).map { "frame \(frames): \($0)" }
            if after.views[AnyHashable(sent)] != movedView {
                findings.append("frame \(frames): the moved row got another view")
            }
            if let rect = after.shown[AnyHashable(sent)], !RowRedrawProbe.draws(AnyHashable(sent), in: after) {
                findings.append("frame \(frames): the moved row at \(rect) draws nothing")
            }
            before = after
        }
        let order = window.shownRooms
        let selected = window.list.room(atRow: window.list.table.selectedRow)
        window.close()
        await store.release()

        // Assert
        #expect(order.first == sent)
        #expect(selected == sent)
        #expect(findings.isEmpty, "\(findings)")
    }

    /// A probe of `window`'s conversation list: one identity per table row, section headers included, so each
    /// rectangle is its own row's.
    static func probe(of window: RoomListWindow) -> RowRedrawProbe {
        RowRedrawProbe(
            table: window.list.table, root: window.window.contentView ?? window.list.view,
            rows: { (0..<window.list.table.numberOfRows).map { row in window.list.room(atRow: row).map(AnyHashable.init) ?? AnyHashable("header row \(row)") } },
            identify: { view in (view as? RoomListRowView).flatMap { row in row.item.map { (AnyHashable($0.id), row.configurationCount) } } })
    }
}
