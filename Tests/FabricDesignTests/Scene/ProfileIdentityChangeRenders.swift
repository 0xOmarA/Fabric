import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The profile panel of a verified person whose identity changes while it is open (C-341: no picture showed the action
/// row after an in-place identity change): the seal and the Verified row give way to Verify…, and Message with the
/// overflow button keep their place, light and dark, in the 320 pt minimum panel.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileIdentityChangeRenders {
    /// Mistake: the panel redrawn for the changed identity drops or moves its action row, or keeps the Verified row.
    @Test func anIdentityChangeInPlaceKeepsTheActionRow() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")
        let size = DesignSize(width: 320, height: 680)
        let user = try UserId("@mara:example.org")
        let own = try UserId("@me:example.org")
        let account = AccountCapabilities(access: .member, versions: .known(SupportedVersions(versions: ["v1.11"])))
        let page = { (standing: PersonStanding) in
            DetailsPlan.personPage(
                of: user, name: "Mara Avery", own: own, account: account, presence: .online,
                status: "Reviewing the release", localTime: ProfileLocalTime(time: "4:25 PM"), trust: PersonTrust(standing: standing))
        }
        let panel = ProfilePanelController(content: page(.verified), focusConversation: {}) { _ in }
        let window = Self.window(size: size)
        window.contentView = panel.view
        defer { window.close() }

        // Act
        var outputs: [(verified: RenderOutput, changed: RenderOutput)] = []
        var slots: [(verified: [CGRect], changed: [CGRect])] = []
        for appearance in RenderSet.a.appearances {
            panel.show(page(.verified))
            panel.view.layoutSubtreeIfNeeded()
            let verifiedSlots = panel.body.actionSlots.map { $0.view.frame }
            let verified = try WindowRenderer.render(
                window, RenderRequest(key: try RenderKey(surface: "s13", state: "person-panel-verified", appearance: appearance, size: size)), into: folder)
            panel.show(page(.changed))
            panel.view.layoutSubtreeIfNeeded()
            let changedSlots = panel.body.actionSlots.map { $0.view.frame }
            let changed = try WindowRenderer.render(
                window, RenderRequest(key: try RenderKey(surface: "s13", state: "person-panel-identity-changed", appearance: appearance, size: size)), into: folder)
            outputs.append((verified, changed))
            slots.append((verifiedSlots, changedSlots))
        }

        // Assert
        #expect(outputs.count == 2)
        for (verified, changed) in outputs {
            let before = RenderedText.texts(in: verified.sidecar)
            let after = RenderedText.texts(in: changed.sidecar)
            #expect(RenderedText.contains(L10n.detailsVerified(), in: before))
            #expect(!RenderedText.contains(L10n.detailsVerified(), in: after))
            #expect(RenderedText.contains(L10n.detailsVerifyPerson(name: UserText("Mara Avery")), in: after))
            #expect(RenderedText.contains(L10n.detailsMessage(), in: before) && RenderedText.contains(L10n.detailsMessage(), in: after))
            #expect(FileManager.default.fileExists(atPath: verified.png.path) && FileManager.default.fileExists(atPath: changed.png.path))
        }
        for (verified, changed) in slots {
            #expect(verified.count == 2)
            #expect(verified == changed, "the action row keeps its place: \(verified) then \(changed)")
        }
    }

    /// Hosts a measured detail surface offscreen, without a title or titlebar controls.
    private static func window(size: DesignSize) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: size.width, height: size.height), styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        return window
    }
}
