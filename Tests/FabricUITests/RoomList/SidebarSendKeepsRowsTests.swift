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
        let probe = RowRedrawProbe(
            table: window.list.table, root: window.window.contentView ?? window.list.view,
            rows: { (0..<window.list.table.numberOfRows).map { row in window.list.room(atRow: row).map(AnyHashable.init) ?? AnyHashable("header row \(row)") } },
            identify: { view in (view as? RoomListRowView).flatMap { row in row.item.map { (AnyHashable($0.id), row.configurationCount) } } })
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
}
