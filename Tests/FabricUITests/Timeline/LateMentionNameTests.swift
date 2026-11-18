import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
@testable import FabricTextLayout
import FabricTestScratchTesting
@testable import FabricSync
@testable import FabricUI
import Foundation
import Synchronization
import Testing

/// A mention of a person the Mac has not loaded (owner report R14, 2026-11-18: "some names continue to be rendered as
/// usernames rather than people's names in the messages", a message beginning with a mention whose pill showed
/// "@localpart:server"). Until the name is known the pill reads the localpart without the server; the timeline asks
/// the loader for the person once; when the name lands the pill reads it in place, and nothing on screen moves.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LateMentionNameTests {
    /// The room.
    nonisolated static let room = try! RoomId("!latemention:example.org")
    /// The person mentioned, whom the Mac knows nothing of.
    nonisolated static let erin = try! UserId("@erin:example.org")

    /// Alice's newest message begins with a mention of Erin: the pill reads "@erin" and the loader is asked for Erin
    /// once; her member event then lands and, frame by frame, the pill comes to read "@Erin Brockovich" while every row
    /// on screen keeps its height and its place and every other row keeps its view, configuration and pixels.
    @Test func aMentionNamedLateReadsTheNameInPlace() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Late mention", members: [ListsStore.alice])
        try await store.sync(
            TimelineWorkTests.messages(40, in: Self.room) + [
                ListsMessage("$mention", in: Self.room, from: ListsStore.alice, type: "m.room.message", content: Hoisted.message, at: 1_700_000_200_000)
            ])
        let fetches = RecordingMentionFetches()
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, events: fetches)
        window.timeline.show(model, history: window.pagination)
        await window.run { !window.timeline.displayed.isEmpty }
        _ = await window.settle(model)
        let before = Self.pills(in: window)
        let mentionRow: Set<TimelineRowID> = Set(window.timeline.displayed.filter { $0.shownEvent?.rawValue == "$mention" }.map(\.id))
        let probe = RowRedrawProbe(timeline: window.timeline, root: window.window.contentView ?? window.timeline.view)

        // Act
        let reads = model.statistics.readsStarted
        try await store.seeMember(#"{"membership":"join","displayname":"Erin Brockovich"}"#, of: Self.erin, in: Self.room, at: 1_700_000_150_000)
        var findings: [String] = []
        var shot = probe.shot()
        var places = window.visibleOffsets()
        for frame in 1...80 {
            await model.untilQueryRunning(atMost: 1)
            await window.timeline.tasks.untilRunning(atMost: 0)
            if window.scheduler.state == .paused, model.statistics.readsStarted > reads {
                break
            }
            await window.frames.untilRunning()
            window.frames.refresh()
            window.layout()
            let next = probe.shot()
            let nextPlaces = window.visibleOffsets()
            findings += probe.changes(from: shot, to: next, exempt: mentionRow).map { "frame \(frame): \($0)" }
            for (row, place) in places {
                guard let now = nextPlaces[row] else {
                    findings.append("frame \(frame): \(row) left the screen")
                    continue
                }
                if abs(now.offset - place.offset) >= 0.5 || abs(now.height - place.height) >= 0.5 {
                    findings.append("frame \(frame): \(row) moved from \(place.offset) (\(place.height) high) to \(now.offset) (\(now.height) high)")
                }
            }
            shot = next
            places = nextPlaces
        }
        let after = Self.pills(in: window)
        window.close()
        await store.release()

        // Assert
        #expect(before == ["@erin"])
        #expect(fetches.asked == [[Self.erin]])
        #expect(after == ["@Erin Brockovich"])
        #expect(findings.isEmpty, "\(findings)")
    }

    /// What the pills of Alice's message read, laid out as its row lays them out, with the names the list learned.
    static func pills(in window: TimelineWindow) -> [String] {
        guard
            let document = window.timeline.displayed.compactMap({ row -> RichDocument? in
                if case .message(let message) = row.content, message.header.event.rawValue == "$mention" { message.document } else { nil }
            }).first, let width = try? LayoutWidth(points: 600)
        else {
            return []
        }
        let prepared = TextLayoutEngine.preparedText(
            for: LayoutRequest(document: document, width: width, style: .standard, names: window.textLayout.names, details: .allCollapsed))
        return prepared.interactiveRegions.filter { if case .mention = $0.target { true } else { false } }.map { prepared.text(in: $0.range) }
    }
}

/// A loader stand-in that fetches no event and records which mentioned people it was asked for.
final class RecordingMentionFetches: EventFetching {
    /// The asks so far.
    private let recorded = Mutex<[[UserId]]>([])

    /// The asks so far, in order.
    var asked: [[UserId]] {
        recorded.withLock { $0 }
    }

    /// Nothing is fetched.
    func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        .unavailable(.ownershipLost)
    }

    /// Records the ask.
    func resolveMentioned(_ people: [UserId], in room: RoomId) async {
        recorded.withLock { $0.append(people) }
    }
}

/// The message of this file's test, whose link holds `//`, kept outside the test body.
private enum Hoisted {
    /// Alice's message, beginning with a mention of Erin.
    static let message = #"""
        {"msgtype":"m.text","body":"Erin: the report is in","format":"org.matrix.custom.html",\#
        "formatted_body":"<a href=\"https://matrix.to/#/@erin:example.org\">Erin</a>: the report is in"}
        """#
}
