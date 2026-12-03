import AppKit
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Testing

/// The live room Settings people card holds its read-only, available and pending actions in every appearance.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomAdminPeopleRenders {
    /// Only the available person has an action. Held moderation retains its text, picture and row.
    @Test func creatorAvailableAndPendingRowsStayDistinct() throws {
        // Arrange
        let target = GalleryUnban()
        let ready = SettingsPersonRow(
            user: "@alex:example.org", name: UserText("Alex"), lines: ["Banned yesterday"], spoken: "Alex, banned yesterday",
            button: (L10n.moderationUnbanConfirm(), #selector(GalleryUnban.run(_:))))
        let held = SettingsPersonRow(
            user: "@mira:example.org", name: UserText("Mira"), lines: ["Banned yesterday"], spoken: "Mira, banned yesterday",
            button: nil, progress: FormsCopy.unbanPending)
        let creator = SettingsPersonRow(
            user: "@jo:example.org", name: UserText("Jo"), lines: [], spoken: "Jo, Creator", button: nil, role: L10n.detailsRoleCreator())
        let card = SettingsCardView.make(rows: [.person(creator), .person(ready), .person(held)], target: target, readOnly: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 148), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = card
        let folder = try DesignRenders.folder(named: "room-admin")

        // Act
        let outputs = try [RenderSet.a, .c].flatMap { set in
            try set.appearances.map { appearance in
                let key = try RenderKey(surface: "c-room-admin", state: "creator-available-pending", appearance: appearance, contrast: set.contrast)
                return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
            }
        }
        let rows = Self.rows(in: card)
        let actionByPerson = rows.reduce(into: [String: [String]]()) { results, row in
            results[row.user] = (row.accessibilityCustomActions() ?? []).map(\.name)
        }
        rows.first { $0.user == ready.user }?.button?.performClick(nil)

        // Assert
        #expect(outputs.count == 4 && target.fired == 1)
        #expect(actionByPerson == [creator.user: [], ready.user: [L10n.moderationUnbanConfirm()], held.user: []])
        #expect(rows.first { $0.user == held.user }?.accessibilityLabel()?.contains(FormsCopy.unbanPending) == true)
        for output in outputs {
            let text = RenderedText.texts(in: output.sidecar).joined(separator: " ")
            #expect(text.contains(L10n.detailsRoleCreator()) && text.contains(FormsCopy.unbanPending))
        }
    }

    /// The person elements that the production card installed.
    private static func rows(in root: NSView) -> [SettingsPersonRowView] {
        root.subviews.flatMap { child in [child as? SettingsPersonRowView].compactMap { $0 } + rows(in: child) }
    }
}

/// The available row sends its action through the same target as the mounted control.
private final class GalleryUnban: NSObject {
    /// Calls received by the offscreen action target.
    private(set) var fired = 0

    /// Records one application action.
    @objc func run(_ sender: NSButton) { fired += 1 }
}
