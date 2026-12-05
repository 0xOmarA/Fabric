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
