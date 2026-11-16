import AppKit
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// What VoiceOver reads of a direct conversation's row in the production window says the person's presence where the
/// row draws it, as the member list and the profile card do: a sighted person sees Alice's dot or ring on her row, and a
/// VoiceOver user hears "Online" or "Away" after her name. The presence comes in `/sync` from the scene's in-process
/// homeserver (`SidebarPresenceCompositionTests`).
@MainActor
@Suite(.scratchDirectory)
struct SidebarPresenceVoiceOverTests {
    /// Online, then offline: the row's element reads its name, then "Online", then "Away" once she goes offline.
    @Test func aDirectRowReadsThePresenceItDraws() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let list = try #require(composition.window?.session?.list)
        let window = composition.window?.window
        let room = try RoomId(SidebarPresenceCompositionTests.direct)
        await scene.settle { scene.syncParked(from: nil) }
        let mark = { SidebarPresenceCompositionTests.mark(of: room, in: list) }

        // Act
        #expect(scene.answerSync(from: nil, with: try SidebarPresenceCompositionTests.response(next: "s1", presence: "online", joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && mark() == .presence(.online) }
        let online = Self.reading(of: room, in: list, window: window)
        #expect(scene.answerSync(from: "s1", with: try SidebarPresenceCompositionTests.response(next: "s2", presence: "offline", joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && mark() == .presence(.away) }
        let away = Self.reading(of: room, in: list, window: window)
        _ = await scene.quit(composition, run: run)

        // Assert
        let parts = { (reading: String?) in reading?.components(separatedBy: ", ") ?? [] }
        #expect(parts(online).count >= 2 && parts(online)[1] == L10n.detailsOnline(), "\(online ?? "nothing")")
        #expect(parts(away).count >= 2 && parts(away)[1] == L10n.detailsAway(), "\(away ?? "nothing")")
    }

    /// What VoiceOver reads for `room`'s row: the label of the row's press target, the element VoiceOver reaches for it.
    static func reading(of room: RoomId, in list: RoomListViewController, window: NSWindow?) -> String? {
        guard let row = SidebarPresenceCompositionTests.row(of: room, in: list) else {
            return nil
        }
        window?.layoutIfNeeded()
        func target(in view: NSView) -> RowPressTarget? {
            (view as? RowPressTarget) ?? view.subviews.lazy.compactMap { target(in: $0) }.first
        }
        return target(in: row).flatMap { $0.accessibilityLabel() }.map(AccessibilityAudit.normalised)
    }
}
