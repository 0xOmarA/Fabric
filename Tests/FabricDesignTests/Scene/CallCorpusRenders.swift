import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// Row 23 of the design corpus (DESIGN.md 5.2) rendered as [S25] draws it: Alice's call in progress and Ben's call
/// ringing, in light and dark. Alice's production call window renders first, from the window's own call coordinator;
/// then it is closed, as the user closes it, so the main window shows Alice's conversation with the production docked
/// call bar along the window's foot, the header's green in-call button and the in-call item in the toolbar (3.25.2),
/// and Ben's ring mirror where the window's own ring anchor placed its panel, at the foot of the list pane (3.25.3).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallCorpusRenders {
    /// Alice's call window, then the main window with the capsule, the in-call item and the mirror, in light and dark: the
    /// call window reads Alice's name and her call's controls in `call-controls` or `call-audio-controls`, the docked bar
    /// spans the window's foot in `call-capsule`, the mirror 8 pt after the rail in `ring-mirror`. The
    /// main window renders are written beside Slack's main window while a huddle's window is hidden, with its docked bar
    /// and green header button (`huddles/038`, light; `huddles/032`, dark).
    @Test func rowTwentyThreeRendersTheCallSurfacesOverAlicesCall() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "calls")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: [.row(.calls)])
            let alice = try #require(manifest.rooms[.aliceDirect])
            let ben = try #require(manifest.rooms[.benDirect])
            await scene.show(alice, in: session)
            let window = try #require(scene.window)
            let size = DesignSize.standard
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: size.width, height: size.height)), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            var outputs: [RenderOutput] = []
            let callWindow = try #require(session.calls.coordinator.window(for: alice)?.window)
            for appearance in RenderSet.a.appearances {
                let callSize = DesignSize(width: Int(callWindow.frame.width), height: Int(callWindow.frame.height))
                let key = try RenderKey(surface: "s25", state: "row23-call-window", appearance: appearance, size: callSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: callWindow, into: folder))
            }
            callWindow.close()
            let shell = try #require(scene.composition.window?.shell)
            try await scene.settle("the docked call bar at the window's foot") { shell.dockBar is CallCapsuleView }
            var placed: [CGRect] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let mirror = try Self.mirror(in: window, session: session, ringing: ben)
                defer { mirror.restore() }
                placed = [shell.dockBar.map { $0.convert($0.bounds, to: nil) } ?? .zero, mirror.frame]
                let key = try RenderKey(surface: "s25", state: "row23-alice-call", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s25-row23", context: .other, into: folder)
            for output in outputs.suffix(2) {
                let light = output.sidecar.render.appearance == .light
                try CallReplica.sideBySide(
                    output,
                    reference: light ? "huddles/038-docked-bar-main-window-joined-header-active-light.png" : "huddles/032-mini-window-floating-with-docked-bar-dark.png")
            }
            return (outputs, placed)
        }

        // Assert
        let (outputs, placed) = run.value
        #expect(outputs.count == 4)
        for output in outputs.prefix(2) {
            let regions = Set(output.sidecar.views.compactMap(\.region))
            #expect(!regions.isDisjoint(with: [.callControls, .callAudioControls]), "\(output.sidecar.render) draws \(regions)")
        }
        for output in outputs.suffix(2) {
            let regions = Set(output.sidecar.views.compactMap(\.region))
            #expect(regions.isSuperset(of: [.callCapsule, .ringMirror, .card, .listPane]), "\(output.sidecar.render) draws \(regions)")
        }
        #expect(placed.count == 2)
        #expect(placed.first?.minX == 0 && placed.first?.width == CGFloat(DesignSize.standard.width) && placed.first?.height == 56)
        #expect(placed.last?.minX == 80)
    }

    /// Ben's ring mirror drawn where the window's ring anchor puts its panel: the production panel is placed again for
    /// the window's size, and its card is lent to the window's content at that frame for the render (an offscreen render
    /// draws one window), to be handed back to the panel by `restore()`.
    static func mirror(in window: NSWindow, session: AccountSession, ringing room: RoomId) throws -> LentMirror {
        let panel = try #require(session.calls.coordinator.ringPanel(for: room))
        panel.place(session.calls.coordinator.ringAnchor(), display: .held)
        let content = try #require(window.contentView)
        let frame = window.convertFromScreen(panel.panel.frame)
        let row = panel.row
        row.removeFromSuperview()
        row.frame = content.convert(frame, from: nil)
        row.appearance = panel.panel.appearance
        content.addSubview(row)
        return LentMirror(panel: panel, frame: frame)
    }
}

/// A ring mirror's card lent to the main window's content for a render.
@MainActor
struct LentMirror {
    /// The panel the card belongs to.
    let panel: RingMirrorPanel
    /// Where the card sits, in the window's coordinates.
    let frame: CGRect

    /// Hands the card back to its panel.
    func restore() {
        panel.row.removeFromSuperview()
        panel.row.appearance = nil
        panel.panel.contentView = panel.row
    }
}
