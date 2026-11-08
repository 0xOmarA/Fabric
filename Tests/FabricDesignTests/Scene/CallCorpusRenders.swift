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
/// ringing, in light and dark. The main window shows Alice's conversation with the call capsule over the card above the
/// composer and Ben's ring mirror at the foot of the list pane, where its child panel sits (3.25.2, 3.25.3); the
/// production call window of Alice's call renders from the window's own call coordinator.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallCorpusRenders {
    /// The main window with the capsule and the mirror, and Alice's call window, in light and dark: the capsule sits
    /// 16 pt from the card's trailing edge in `call-capsule`, the mirror 8 pt after the list pane's leading edge in
    /// `ring-mirror`, and the call window reads Alice's name and her call's controls in `call-controls` or
    /// `call-audio-controls`.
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
            var outputs: [RenderOutput] = []
            var placed: [CGRect] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let overlays = try Self.overlays(in: window, session: session, ringing: ben)
                defer { overlays.views.forEach { $0.removeFromSuperview() } }
                placed = overlays.frames
                let key = try RenderKey(surface: "s25", state: "row23-alice-call", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let callWindow = try #require(session.calls.coordinator.window(for: alice)?.window)
            for appearance in RenderSet.a.appearances {
                let size = DesignSize(width: Int(callWindow.frame.width), height: Int(callWindow.frame.height))
                let key = try RenderKey(surface: "s25", state: "row23-call-window", appearance: appearance, size: size)
                outputs.append(try await scene.render(RenderRequest(key: key), of: callWindow, into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s25-row23", context: .other, into: folder)
            return (outputs, placed)
        }

        // Assert
        let (outputs, placed) = run.value
        #expect(outputs.count == 4)
        for output in outputs.prefix(2) {
            let regions = Set(output.sidecar.views.compactMap(\.region))
            #expect(regions.isSuperset(of: [.callCapsule, .ringMirror, .card, .listPane]), "\(output.sidecar.render) draws \(regions)")
        }
        for output in outputs.suffix(2) {
            let regions = Set(output.sidecar.views.compactMap(\.region))
            #expect(!regions.isDisjoint(with: [.callControls, .callAudioControls]), "\(output.sidecar.render) draws \(regions)")
        }
        #expect(placed.count == 2)
    }

    /// The capsule over the card and the mirror over the list pane, added to the window's views as their panel and
    /// host place them, with their frames in window coordinates.
    static func overlays(in window: NSWindow, session: AccountSession, ringing room: RoomId) throws -> (views: [NSView], frames: [CGRect]) {
        let size = DesignSize.standard
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: size.width, height: size.height)), display: false)
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let card = try #require(Self.view(identified: "fabric.design.card", in: content))
        let list = try #require(Self.view(identified: "fabric.design.list-pane", in: content))
        let accessory = Self.composer(in: card)
        let cardInWindow = card.convert(card.bounds, to: nil)
        let accessoryTop = accessory.map { $0.convert($0.bounds, to: nil).maxY }
        let alice = CorpusPerson.alice
        let capsule = CallCapsuleView(
            name: UserText(alice.displayName), face: .personMonogram(userID: alice.userID, name: alice.displayName), microphone: .unmuted, held: false,
            duration: "12:04") { _ in }
        capsule.frame = card.convert(CallCapsuleView.frame(in: cardInWindow, accessoryTop: accessoryTop), from: nil)
        card.addSubview(capsule)
        let snapshot = try #require(session.calls.live[room])
        let ben = CorpusPerson.ben
        let mirror = RingMirrorView(
            content: RingMirrorContent(CallFacts(snapshot, after: nil)), name: UserText(ben.displayName),
            face: .personMonogram(userID: ben.userID, name: ben.displayName)) { _ in }
        mirror.appearance = NSAppearance(named: .darkAqua)
        let listInWindow = list.convert(list.bounds, to: nil)
        let origin = RingMirrorAnchor.listPaneFoot(railTrailing: listInWindow.minX, footerTop: listInWindow.minY)
        mirror.frame = content.convert(CGRect(origin: origin, size: RingMirrorView.size), from: nil)
        content.addSubview(mirror)
        return ([capsule, mirror], [capsule.convert(capsule.bounds, to: nil), mirror.convert(mirror.bounds, to: nil)])
    }

    /// The view under `root` whose identifier is exactly `identifier`.
    static func view(identified identifier: String, in root: NSView) -> NSView? {
        if root.identifier?.rawValue == identifier {
            return root
        }
        for subview in root.subviews {
            if let found = view(identified: identifier, in: subview) {
                return found
            }
        }
        return nil
    }

    /// The card's composer, the view whose class names it.
    static func composer(in root: NSView) -> NSView? {
        for subview in root.subviews where !subview.isHidden {
            if String(describing: type(of: subview)).contains("Composer"), subview.bounds.height > 20 {
                return subview
            }
            if let found = composer(in: subview) {
                return found
            }
        }
        return nil
    }
}
