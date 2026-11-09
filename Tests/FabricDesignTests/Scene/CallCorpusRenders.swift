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
/// call bar along the window's foot, the header's green in-call button and Alice's live call row in the transcript, with
/// nothing in the toolbar, as Slack's title bar carries nothing for a huddle (3.25.2), and Ben's ring mirror where the
/// window's own ring anchor placed its panel, at the foot of the list pane (3.25.3).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallCorpusRenders {
    /// Alice's call window, then the main window with the docked bar, the live call row and the mirror, in light and dark: the
    /// call window reads Alice's name and her call's controls in `call-controls` or `call-audio-controls`, the docked bar
    /// spans the window's foot in `call-capsule`, the mirror 8 pt after the rail in `ring-mirror`. The
    /// main window renders are written beside Slack's main window while a huddle's window is hidden, with its docked bar
    /// and green header button (`huddles/038`, light; `huddles/032`, dark). Then Ben's conversation while his call rings,
    /// light and dark, with the header's Join pill, Slack's mint ringing state, written beside `huddles/039`.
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
            var ringing: [RenderOutput] = []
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
            await scene.show(ben, in: session)
            try await scene.settle("Ben's header offers Join") {
                scene.composition.window?.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled))
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s25", state: "row23-ben-ringing", appearance: appearance)
                let output = try await scene.render(RenderRequest(key: key), into: folder)
                if appearance == .light {
                    try CallReplica.sideBySide(output, reference: "huddles/039-channel-timeline-huddle-live-join-button-not-joined-light.png")
                }
                ringing.append(output)
            }
            return (outputs + ringing, placed)
        }

        // Assert
        let (outputs, placed) = run.value
        #expect(outputs.count == 6)
        for output in outputs.prefix(2) {
            let regions = Set(output.sidecar.views.compactMap(\.region))
            #expect(!regions.isDisjoint(with: [.callControls, .callAudioControls]), "\(output.sidecar.render) draws \(regions)")
        }
        for output in outputs.dropFirst(2).prefix(2) {
            let regions = Set(output.sidecar.views.compactMap(\.region))
            #expect(regions.isSuperset(of: [.callCapsule, .ringMirror, .card, .listPane]), "\(output.sidecar.render) draws \(regions)")
        }
        for output in outputs.suffix(2) {
            #expect(output.sidecar.views.contains { $0.region == .conversationHeader }, "\(output.sidecar.render)")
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
        // The panel lets go of the card first, so the card belongs to the main window alone while it is lent.
        panel.panel.contentView = NSView(frame: CGRect(origin: .zero, size: RingMirrorView.size))
        row.removeFromSuperview()
        // On screen the mirror is a panel above the list pane. Offscreen the critic pass draws the list pane's glass
        // content again over its emulated platter, so the card goes into that content to be drawn with it, on top.
        let host = Self.glass(in: content, holding: frame)?.contentView ?? content
        row.frame = host.convert(frame, from: nil)
        row.appearance = panel.panel.appearance
        host.addSubview(row)
        return LentMirror(panel: panel, frame: frame)
    }

    /// The smallest glass view under `view` whose frame in the window holds `frame` and that has content.
    static func glass(in view: NSView, holding frame: CGRect) -> NSGlassEffectView? {
        var found: NSGlassEffectView?
        func walk(_ view: NSView) {
            if let glass = view as? NSGlassEffectView, glass.contentView != nil, glass.convert(glass.bounds, to: nil).contains(frame) {
                if found.map({ glass.bounds.width * glass.bounds.height < $0.bounds.width * $0.bounds.height }) ?? true {
                    found = glass
                }
            }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found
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
