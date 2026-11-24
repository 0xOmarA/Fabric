import AppKit
import FabricCore
import FabricTestTime
import Testing

@testable import FabricUI

/// Late administration sections leave the cards already on screen available to the user.
@MainActor
struct RoomAdminCardUpdatesTests {
    /// Completing a sibling read keeps the existing settings view and its mounted Appendix card.
    @Test func addingAnAdministrationSectionKeepsExistingCards() throws {
        // Arrange
        let room = try RoomId("!room:example.org")
        let settings = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let tab = RoomSettingsTabController(model: model)
        let window = DirectoryPointerTests.window(for: tab)
        defer { window.close() }
        let first = SettingsCardView(rows: [.note("No addresses.")], target: nil, readOnly: false)
        let second = SettingsCardView(rows: [.note("No bans.")], target: nil, readOnly: false)
        tab.appendix = [first]
        DirectoryPointerTests.apply(tab, in: window)
        let core = try #require(DirectoryPointerTests.views(of: SettingsCardView.self, in: tab.view).first { $0 !== first })
        let mounted = try #require(DirectoryPointerTests.views(of: NSStackView.self, in: tab.view).first {
            $0.arrangedSubviews.contains { $0 === first }
        })

        // Act
        tab.appendix = [first, second]
        DirectoryPointerTests.apply(tab, in: window)
        let current = DirectoryPointerTests.views(of: SettingsCardView.self, in: tab.view)
        let retainsCore = current.contains { $0 === core }
        let retainsFirst = mounted.arrangedSubviews.contains { $0 === first }
        let mountsSecond = mounted.arrangedSubviews.contains { $0 === second }

        // Assert
        #expect(retainsCore && retainsFirst && mountsSecond)
        #expect(tab.appendix == [first, second])
    }
}
