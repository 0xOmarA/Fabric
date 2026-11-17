import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// The room's rules read after the rows (the owner's report of 2026-11-17: opening a conversation drew every visible row
/// a second time a moment after it showed): the rows take what the rules let them offer without being configured, laid
/// out or drawn again. Only a row whose drawing follows the rules (its reaction pills here) is configured. Checked
/// frame by frame with `RowRedrawProbe`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LateRulesReadTests {
    /// The room.
    static let room = try! RoomId("!late-rules:example.org")
    /// The first message's time.
    static let start: Int64 = 1_756_000_000_000

    /// Thirty messages from Alice and the account in turn, Bob reacting to every sixth from the fourth.
    static func store() async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Late rules", members: [ListsStore.alice, ListsStore.bob])
        var events: [ListsMessage] = []
        for index in 0..<30 {
            events.append(
                ListsMessage(
                    "$m\(index)", in: room, from: index % 2 == 0 ? ListsStore.alice : ListsStore.me, body: "message \(index) of the conversation",
                    at: start + Int64(index) * 2_000))
            if index % 6 == 3 {
                events.append(
                    ListsMessage(
                        "$r\(index)", in: room, from: ListsStore.bob, type: "m.reaction",
                        content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m\#(index)","key":"👍"}}"#, at: start + Int64(index) * 2_000 + 1_000))
            }
        }
        try await store.sync(events)
        return store
    }

    /// Whether `item` draws reaction pills.
    static func showsReactions(_ item: TimelineItem) -> Bool {
        !(TimelineRowHeader.header(of: item.content)?.reactions.isEmpty ?? true)
    }

    /// The conversation opens with its rules held, its rows on screen; then the rules are read: in every frame each row
    /// without reactions keeps its view, its configuration, its place and its pixels and is marked for no layout or
    /// drawing; each row with reactions is configured; and a row's actions follow the rules (Delete on the account's
    /// own message, which only read rules offer).
    @Test func aLateRulesReadConfiguresOnlyTheRowsWithReactions() async throws {
        // Arrange
        let store = try await Self.store()
        let gate = RulesGate(store.readers)
        let window = TimelineWindow(store: store, reader: gate)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        let opened = await window.settle(model)
        // The rules' first read starts at the list's first frame and waits at the gate.
        await gate.untilHeld()
        let readBefore = window.timeline.roomRulesRead
        let rowsBefore = window.rowViews()
        let own = try #require(rowsBefore.values.first { view in
            view.item.map { TimelineRowHeader.header(of: $0.content)?.sender == ListsStore.me && !Self.showsReactions($0) } ?? false
        })
        let ownActionsBefore = own.accessibilityCustomActions()?.map(\.name) ?? []
        let configuredBefore = rowsBefore.mapValues(\.configurationCount)
        let withReactions = Set(rowsBefore.compactMap { index, view in view.item.map(Self.showsReactions) == true ? index : nil })
        let probe = RowRedrawProbe(timeline: window.timeline, root: window.window.contentView ?? window.timeline.view)
        let exempt = Set(withReactions.map { AnyHashable(window.timeline.displayed[$0].id) })
        let waiting = model.roomCapabilities.runningTasks
        var before = probe.shot()
        var findings: [String] = []
        var frames = 0

        // Act
        gate.release()
        await model.roomCapabilities.untilRunning(atMost: waiting - 1)
        for _ in 0..<10 where !window.timeline.roomRulesRead {
            await window.frames.untilRunning()
            // Laid out, and every row's mark for drawing cleared, before the frame (the test window is never shown, so
            // nothing draws it and clears the marks): a mark after it is the frame's.
            window.layout()
            let markedBefore = window.rowViews().values.filter(\.needsDisplay).count
            for view in window.rowViews().values {
                view.needsDisplay = false
            }
            window.frames.refresh()
            frames += 1
            for (index, view) in window.rowViews() where !withReactions.contains(index) && (view.needsLayout || view.needsDisplay) {
                findings.append(
                    "frame \(frames): row \(index) was marked for \(view.needsLayout ? "layout" : "drawing") (\(markedBefore) rows were marked before the frame)")
            }
            window.layout()
            let after = probe.shot()
            findings += probe.changes(from: before, to: after, exempt: exempt).map { "frame \(frames): \($0)" }
            before = after
        }
        let readAfter = window.timeline.roomRulesRead
        let rowsAfter = window.rowViews()
        let ownActionsAfter = own.accessibilityCustomActions()?.map(\.name) ?? []
        let reconfigured = rowsAfter.filter { index, view in view.configurationCount != configuredBefore[index] }.keys
        window.close()
        await store.release()

        // Assert
        #expect(opened.problems.isEmpty, "\(opened.problems)")
        #expect(!readBefore, "the rows showed before the rules were read")
        #expect(readAfter)
        #expect(rowsBefore.count - withReactions.count >= 8, "rows without reactions on screen: \(rowsBefore.count - withReactions.count)")
        #expect(withReactions.count >= 2, "rows with reactions on screen: \(withReactions.count)")
        #expect(findings.isEmpty, "\(findings.prefix(6))")
        #expect(Set(reconfigured) == withReactions, "configured again: \(reconfigured.sorted()), with reactions: \(withReactions.sorted())")
        #expect(!ownActionsBefore.contains(TimelineRowAction.delete.title))
        #expect(ownActionsAfter.contains(TimelineRowAction.delete.title))
    }
}
