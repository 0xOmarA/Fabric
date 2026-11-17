import AppKit
import FabricCore
@testable import FabricPlatform
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The in-app driver's reads of drawn rows (`rows`, `rows-record`), which the real-app row B30 reads at every frame of a
/// send: each timeline message reads its row view's identity, configure count, label, cell kind and whether its text
/// is drawn; the identity stays while the view does; a recording reads them at every tick and stops by itself at its
/// limit, so a recording a row never stopped does not outlive that limit.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SuiteRowsTests {
    /// The room.
    static let room = try! RoomId("!rows:example.org")

    /// Alice's message `body` at `second` seconds past the base time.
    static func message(_ id: String, _ body: String, at second: Int64) -> ListsMessage {
        ListsMessage(id, in: room, from: ListsStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#,
                     at: 1_700_000_100_000 + second * 1_000)
    }

    /// The driver's answer to `argv` in this process.
    static func answer(_ argv: [String]) -> SuiteDriverCommands.Answer {
        SuiteDriverCommands.answer(argv, pid: ProcessInfo.processInfo.processIdentifier) { NSApplication.shared }.answer
    }

    /// The JSON lines of `out` whose label holds `words`.
    static func lines(_ out: String, holding words: String) -> [[String: Any]] {
        out.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { ($0["label"] as? String)?.contains(words) == true }
    }

    /// A window over eight messages of Alice's.
    static func window(_ store: ListsStore) async throws -> TimelineWindow {
        try await store.join(room, name: "Rows", members: [ListsStore.alice])
        try await store.sync((0..<8).map { message("$m\($0)", "short \($0)", at: Int64($0)) })
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        window.layout()
        return window
    }

    /// `rows` lists the conversation's messages with their views' identities, kinds and text; a recording's ticks list
    /// them too; a message arriving later leaves the other rows' identities and configure counts as they were; `stop`
    /// without a recording and an unknown argument are refused.
    @Test func rowsReadEachMessagesViewAndTextAndARecordingReadsThemPerTick() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)

        // Act
        let before = Self.lines(Self.answer(["rows", pid]).out, holding: "short")
        let started = Self.answer(["rows-record", pid, "start"])
        try await store.sync([Self.message("$later", "later one", at: 20)])
        let later = TimelineRowID.item(.event(try EventId("$later")))
        await window.run { window.timeline.displayed.contains { $0.id == later } && window.scheduler.state == .paused }
        window.layout()
        let stopped = Self.answer(["rows-record", pid, "stop"])
        let after = Self.lines(Self.answer(["rows", pid]).out, holding: "short")
        let none = Self.answer(["rows-record", pid, "stop"])
        let unknown = Self.answer(["rows-record", pid, "again"])

        // Assert
        #expect(before.count >= 5, "read \(before.count) rows")
        #expect(before.allSatisfy { ($0["text"] as? Bool) == true && ($0["kind"] as? String) == "timeline.message" })
        let views = Dictionary(before.map { (($0["label"] as? String) ?? "", ($0["view"] as? String) ?? "") }) { first, _ in first }
        let counts = Dictionary(before.map { (($0["label"] as? String) ?? "", ($0["configurations"] as? Int) ?? -1) }) { first, _ in first }
        let kept = after.filter { views[($0["label"] as? String) ?? ""] == ($0["view"] as? String) }
        let unchanged = after.filter { counts[($0["label"] as? String) ?? ""] == ($0["configurations"] as? Int) }
        #expect(kept.count == before.count, "kept \(kept.count) of \(before.count) views")
        #expect(unchanged.count == before.count, "\(unchanged.count) of \(before.count) configure counts unchanged")
        #expect(started.status == 0 && started.out == "recording\n")
        let ticks = stopped.out.split(separator: "\n")
        #expect(stopped.status == 0 && !ticks.isEmpty && ticks.allSatisfy { $0.contains("\"rows\"") && $0.contains("\"tick\"") })
        #expect(none.status == 3)
        #expect(unknown.status == 64)
        #expect(!SuiteRows.isRecording)
    }

    /// A recording nobody stops ends by itself at its limit: its timer stops and its ticks stay at the limit.
    @Test func aRecordingNobodyStopsEndsByItselfAtItsLimit() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)
        let limit = SuiteRows.limit
        SuiteRows.limit = 3
        defer { SuiteRows.limit = limit }

        // Act: the start reads one tick; the recording is stepped tick by tick, never by the clock.
        _ = Self.answer(["rows-record", pid, "start"])
        var running: [Bool] = []
        for _ in 0..<5 {
            SuiteRows.tick()
            running.append(SuiteRows.isRecording)
        }
        let stopped = Self.answer(["rows-record", pid, "stop"])
        _ = window

        // Assert
        #expect(running == [true, false, false, false, false], "running after each tick: \(running)")
        #expect(stopped.status == 0 && stopped.out.split(separator: "\n").count == 3)
    }
}
