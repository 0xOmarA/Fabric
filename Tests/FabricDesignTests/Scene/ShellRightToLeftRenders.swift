import AppKit
import FabricAppRole
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// AppKit reads direction before the first window, so test the ring panel in a fresh process.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRightToLeftRenders {
    @Test func ringMirrorSitsOverTheListPaneInAWindowLaunchedRightToLeft() async throws {
        let child = try await RenderChild.rightToLeft.run()
        #expect(child.status == 0 && child.log.contains("childPlacesTheRingMirrorOverTheListPane"), "\(child.summary)")
    }
}

@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRightToLeftChild {
    @Test(.enabled(if: RenderChild.rightToLeft.isRunning))
    func childPlacesTheRingMirrorOverTheListPane() async throws {
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleTextDirection"] = true
        domain["NSForceRightToLeftWritingDirection"] = true
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        let direction = NSApplication.shared.userInterfaceLayoutDirection
        try #require(direction == .rightToLeft, "AppKit took its layout direction before the child set right to left")

        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: [.row(.calls)])
            let ben = try #require(manifest.rooms[.benDirect])
            await scene.show(ben, in: session)
            try await scene.settle("Ben's call rings") { session.calls.coordinator.ringPanel(for: ben) != nil }
            let window = try #require(scene.window)
            let controller = try #require(scene.composition.window)
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: DesignSize.standard.width, height: DesignSize.standard.height)), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            let panel = try #require(session.calls.coordinator.ringPanel(for: ben))
            panel.place(session.calls.coordinator.ringAnchor(), display: .held)
            let list = controller.split.listItem.viewController.view
            return RingPlacement(
                mirror: window.convertFromScreen(panel.panel.frame), rail: controller.shell.rail.convert(controller.shell.rail.bounds, to: nil),
                list: list.convert(list.bounds, to: nil), content: try #require(window.contentView).bounds, field: controller.shell.field.userInterfaceLayoutDirection)
        }

        let placed = run.value
        #expect(placed.field == .rightToLeft)
        #expect(placed.mirror.maxX == placed.rail.minX - 8, "\(placed.mirror) \(placed.rail)")
        #expect(placed.mirror.minX >= placed.list.minX && placed.mirror.maxX <= placed.list.maxX, "\(placed.mirror) \(placed.list)")
        #expect(placed.mirror.minX >= 0 && placed.mirror.maxX <= placed.content.maxX, "\(placed.mirror) \(placed.content)")
    }
}

/// Where the ring mirror sits in a window launched right to left, in the window's coordinates.
struct RingPlacement: Sendable {
    /// The mirror.
    let mirror: CGRect
    /// The rail.
    let rail: CGRect
    /// The list pane.
    let list: CGRect
    /// The window's content.
    let content: CGRect
    /// The shell's layout direction.
    let field: NSUserInterfaceLayoutDirection
}
