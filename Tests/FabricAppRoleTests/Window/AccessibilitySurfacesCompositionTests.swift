import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// DESIGN.md 3.32's audit over every surface of the production window in turn, carried from W14.15's revision 2 row
/// (`accessibilityAuditPassesOnEverySurface`): the conversation, its thread, the header's tabs, the rail's three views,
/// search's suggestions and results, a person's profile and the conversation's details beside it, File › New Room's sheet and every
/// Settings pane each pass `AccessibilityAudit` (roles, labels and tooltips, named images and
/// lists, grouped radio buttons, no key in a label, every control reachable), the system's own window widgets aside.
/// SwiftUI's forms build no in-process tree until a client is announced; `SwiftUIFormsAccessibilityTests` covers them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccessibilitySurfacesCompositionTests {
    /// Every surface passes the audit, and the sweep visited each of them; the composer's emoji picker is audited in a
    /// window of its own, as the scene never puts its popover on screen. The header tabs after Messages are Threads,
    /// Pins (its empty state here; `PinsTabCompositionTests` audits it with pinned messages) and Files (its Photos &
    /// Videos switch among what is audited); a tab missing from the header leaves the count of surfaces short.
    @Test func accessibilityAuditPassesOnEverySurface() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        let window = open.window
        var sweep = SurfaceSweep()
        await open.waitUntilOwned()

        // Act
        try await open.showRoomWithRows(open.rooms[0])
        sweep.audit("conversation", window.window)
        window.pane.composerSurface.emojiButton.performClick(nil)
        let picker = window.pane.composer?.emojiPicker
        sweep.audit("emoji picker", VoiceOverSweepTests.hosting(picker))
        picker?.close()
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        sweep.audit("thread card", window.window)
        window.closeThread()
        for (index, tab) in window.header.tabs.enumerated().dropFirst() where !tab.isHidden {
            await open.scene.settled { tab.performClick(nil) }
            _ = await open.scene.rest()
            sweep.audit("header tab \(index)", window.window)
        }
        await open.scene.settled { window.header.tabs[0].performClick(nil) }
        for (index, tile) in window.shell.rail.tabTiles.enumerated() {
            await open.scene.settled { tile.performClick(nil) }
            _ = await open.scene.rest()
            sweep.audit("rail view \(index)", window.window)
        }
        let search = try #require(window.search)
        await open.scene.settled { window.perform(.search) }
        let suggestions = window.searchField.driver.panel
        await open.scene.settle { !suggestions.isHidden }
        try #require(!suggestions.isHidden)
        sweep.audit("search suggestions", window.window)
        await open.scene.settled {
            window.searchField.driver.hide()
            search.search(for: "reply")
        }
        await open.scene.settle { if case .shown = search.page.model.state { true } else { false } }
        sweep.audit("search results", window.window)
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil }
        sweep.audit("profile panel", window.window)
        open.session.open(open.rooms[0], origin: .keyboard)
        window.showRoomInfo()
        await open.commandsSettled()
        sweep.audit("details", window.window)
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.newRoom) }
        _ = await open.scene.rest()
        sweep.audit("new room sheet", window.form?.window)
        let panes: [SettingsPane] = [
            .account(open.account.key, tab: .accountInformation), .account(open.account.key, tab: .devices), .notifications, .appearance,
            .messagesAndMedia, .calls, .privacyAndSecurity, .agents(request: nil), .storage, .advanced,
        ]
        for pane in panes {
            window.openSettings(pane)
            _ = await open.scene.rest()
            sweep.audit("settings \(pane)", window.settings?.window)
        }
        await open.close()

        // Assert
        #expect(sweep.findings.isEmpty, "\(sweep.findings.joined(separator: "\n"))")
        #expect(sweep.missing.isEmpty, "no window to audit for \(sweep.missing)")
        #expect(sweep.visited.count == 1 + 1 + 1 + 3 + 3 + 2 + 1 + 1 + 1 + panes.count, "\(sweep.visited)")
    }

    /// The sweep fails on a surface with a planted mistake: a symbol-only button with no label or tooltip added to the
    /// conversation card is found, by its path, and the card passes again once it goes.
    @Test func surfaceSweepFailsOnAPlantedMistake() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let planted = NSButton(image: NSImage(size: NSSize(width: 16, height: 16)), target: nil, action: nil)
        planted.frame = CGRect(x: 40, y: 40, width: 28, height: 28)

        // Act
        var clean = SurfaceSweep()
        clean.audit("conversation", window.window)
        window.shell.conversationCard.view.addSubview(planted)
        var broken = SurfaceSweep()
        broken.audit("conversation", window.window)
        planted.removeFromSuperview()
        var again = SurfaceSweep()
        again.audit("conversation", window.window)
        await open.close()

        // Assert
        #expect(clean.findings.isEmpty, "\(clean.findings)")
        #expect(broken.findings.contains { $0.hasPrefix("conversation:") && $0.contains("NSButton") }, "\(broken.findings)")
        #expect(again.findings.isEmpty, "\(again.findings)")
    }
}

/// The audit of one surface after another, each laid out first, with what it found.
@MainActor
struct SurfaceSweep {
    /// The findings, each prefixed with its surface.
    private(set) var findings: [String] = []
    /// The surfaces audited.
    private(set) var visited: [String] = []
    /// The surfaces that had no window.
    private(set) var missing: [String] = []

    /// Audits `window` as the surface `name`.
    mutating func audit(_ name: String, _ window: NSWindow?) {
        visited.append(name)
        guard let window else {
            missing.append(name)
            return
        }
        window.layoutIfNeeded()
        findings += VoiceOverSweep.findings(of: window).map { "\(name): \($0)" }
    }
}
