import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The window's first frames after a launch, frame by frame (the owner's report of 2026-11-18, "the app seems to be
/// full of these flickers"): an account whose store holds its conversations shows its list with every conversation
/// once it shows any, never a part of the list first or a list that empties again. Before the store's first read the
/// list shows nothing, as C38 asks of a read shorter than the loading wait (measured: no list, then the list with no
/// row, then all 11 rows: ten conversations and their section's header).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LaunchFramesCompositionTests {
    /// What the window shows now: its list's rows and its conversation's rows, or that it has no window yet.
    static func frame(of composition: AppComposition) -> String {
        guard let window = composition.window else {
            return "no window"
        }
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let list = window.session.map { "list with \($0.list.table.numberOfRows) rows" } ?? "no list"
        let conversation = window.timeline.view.isHiddenOrHasHiddenAncestor ? "no conversation" : "conversation with \(window.timeline.table.numberOfRows) rows"
        return "\(list), \(conversation)"
    }

    /// Ten conversations in the store: from the launch until the list settles, it shows no rows, then all of them,
    /// never some first and never none again.
    @Test func theListShowsEveryConversationAtOnceAfterALaunch() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let rooms = try (0..<10).map { try RoomId("!room\($0):fabric.test") }
        try await scene.join(rooms.enumerated().map { SceneRoom(room: $0.element, name: "Room \($0.offset)") }, in: account.key)
        try await scene.sync(rooms.enumerated().map { index, room in
            SceneMessage.text("$m\(index)-0:fabric.test", in: room, body: "message \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
        }, in: account.key)
        let composition = scene.composition()
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: composition)
            if frames.last != now {
                frames.append(now)
            }
        }

        // Act
        let run = scene.launch(composition)
        record()
        await scene.settle {
            record()
            return composition.window?.session?.list.table.numberOfRows ?? 0 >= 10
        }
        _ = await scene.rest()
        record()
        let open = OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: rooms)
        await open.close()

        // Assert
        let counts = frames.compactMap { frame in frame.split(separator: " ").dropFirst(2).first.flatMap { Int($0) } }
        let firstShown = counts.firstIndex { $0 > 0 }
        #expect(firstShown.map { counts[$0] } == counts.last, "the list's rows, frame by frame: \(frames)")
        #expect(firstShown.map { counts[$0...].allSatisfy { $0 > 0 } } == true, "\(frames)")
    }
}
