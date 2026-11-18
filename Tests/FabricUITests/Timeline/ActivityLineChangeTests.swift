import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// A choice of activity lines changed while the conversation is open (DESIGN 3.8.8.7: "rebuilds the open lists from
/// what they hold, keeping the row the person reads where it is"): the lines of the kind leave or come back in the
/// middle of the list in one update; the row the person reads keeps its place; no row is drawn twice or empty; every
/// row the change does not touch keeps its view, its configuration and its pixels in every frame; and the list settles
/// without swapping between two sets of rows. Checked frame by frame with `RowRedrawProbe`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityLineChangeTests {
    /// The room.
    static let room = try! RoomId("!change:example.org")
    /// The first message's time.
    static let start: Int64 = 1_756_000_000_000

    /// Eighty messages from Alice and the account in turn, a new person joining after every fifth.
    static func store() async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Change", members: [ListsStore.alice])
        var events: [ListsMessage] = []
        for index in 0..<80 {
            events.append(
                ListsMessage(
                    "$m\(index)", in: room, from: index % 2 == 0 ? ListsStore.alice : ListsStore.me, body: "message \(index) of the conversation",
                    at: start + Int64(index) * 2_000))
            if index % 5 == 4 {
                let person = try UserId("@p\(index):example.org")
                events.append(
                    ListsMessage(
                        "$j\(index)", in: room, from: person, type: "m.room.member", content: #"{"membership":"join","displayname":"Person \#(index)"}"#,
                        at: start + Int64(index) * 2_000 + 1_000, stateKey: person.rawValue))
            }
        }
        try await store.sync(events)
        return store
    }

    /// What one change did, frame by frame.
    struct Change {
        /// The problems, by frame.
        var findings: [String] = []
        /// The frames it took.
        var frames = 0
    }

    /// Applies `visibility` to `model` shown in `window` and gives the list frames until the new window is applied and
    /// it rests, comparing every frame with the one before: rows that left or whose content changed (a message joining
    /// the run above once a join between them left) may change; every other row keeps its view, its configuration and
    /// its pixels; the row read keeps its top; no row is listed twice.
    static func change(to visibility: ActivityLineVisibility, model: TimelineModel, window: TimelineWindow, reading: TimelineRowID) async -> Change {
        let probe = RowRedrawProbe(timeline: window.timeline, root: window.window.contentView ?? window.timeline.view)
        let applications = model.statistics.applications
        let offset = Self.offset(of: reading, in: window)
        var before = probe.shot()
        var shown = window.timeline.displayed
        var change = Change()
        model.showActivity(visibility)
        for _ in 0..<40 {
            await model.untilQueryRunning(atMost: 1)
            await window.timeline.tasks.untilRunning(atMost: 0)
            if window.scheduler.state == .paused, model.statistics.applications > applications {
                break
            }
            await window.frames.untilRunning()
            window.frames.refresh()
            window.layout()
            change.frames += 1
            let after = probe.shot()
            let now = Dictionary(window.timeline.displayed.map { ($0.id, $0) }) { first, _ in first }
            let touched = Set(shown.filter { now[$0.id] != $0 }.map { AnyHashable($0.id) })
            change.findings += probe.changes(from: before, to: after, exempt: touched).map { "frame \(change.frames): \($0)" }
            let ids = window.timeline.displayed.map(\.id)
            if Set(ids).count != ids.count {
                change.findings.append("frame \(change.frames): a row is listed twice")
            }
            if let moved = Self.offset(of: reading, in: window), let offset, abs(moved - offset) > 0.5 {
                change.findings.append("frame \(change.frames): the row read moved from \(offset) to \(moved)")
            }
            before = after
            shown = window.timeline.displayed
        }
        return change
    }

    /// The distance of `row`'s top from the viewport's top.
    static func offset(of row: TimelineRowID, in window: TimelineWindow) -> CGFloat? {
        guard let index = window.timeline.index(of: row) else {
            return nil
        }
        return window.timeline.table.rect(ofRow: index).minY - window.timeline.scrollView.contentView.documentVisibleRect.minY
    }

    /// Joins and leaves hidden and shown again while the person reads the middle of the conversation: each change is one
    /// update, the joins leave and come back, and nothing else on screen is drawn again or moves under the row read.
    @Test func hidingAndShowingJoinsKeepsTheRowReadStill() async throws {
        // Arrange
        let store = try await Self.store()
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        // The room's rules are read before the change, so their late read is not part of what the change does.
        await window.run { window.timeline.roomRulesRead }
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: (window.timeline.table.bounds.height / 2).rounded()))
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
        _ = await window.settle(model)
        let visible = window.visibleOffsets()
        let reading = try #require(window.timeline.displayed.map(\.id).first { row in
            (visible[row]?.offset ?? -1) >= 0 && { if case .item(.event(let event)) = row { event.rawValue.hasPrefix("$m") } else { false } }()
        })
        let joinsShown = window.timeline.displayed.filter { if case .stateChange = $0.content { true } else { false } }.count

        // Act
        let hiding = await Self.change(to: ActivityLineVisibility(hidden: [.joinsAndLeaves]), model: model, window: window, reading: reading)
        let joinsHidden = window.timeline.displayed.filter { if case .stateChange = $0.content { true } else { false } }.count
        let settledHidden = await window.settle(model)
        let showing = await Self.change(to: .everything, model: model, window: window, reading: reading)
        let joinsBack = window.timeline.displayed.filter { if case .stateChange = $0.content { true } else { false } }.count
        let settledShown = await window.settle(model)
        window.close()
        await store.release()

        // Assert
        #expect(joinsShown > 2)
        #expect(joinsHidden == 0)
        #expect(joinsBack == joinsShown)
        #expect(hiding.findings.isEmpty, "\(hiding.findings)")
        #expect(showing.findings.isEmpty, "\(showing.findings)")
        #expect(settledHidden.problems.isEmpty, "\(settledHidden.problems)")
        #expect(settledShown.problems.isEmpty, "\(settledShown.problems)")
    }
}
