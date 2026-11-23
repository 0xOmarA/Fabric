import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// The first click from another app on the conversation header (the lead's decision of 2026-11-13): the call controls,
/// whose press everyone in the room sees, refuse it, so a click meant to bring Fabric forward only does that and the next
/// one acts; every other header control keeps acting on it. Read in the real window: the window's hit test finds the
/// control at its middle, and that control answers `acceptsFirstMouse(for:)`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeaderFirstClickCompositionTests {
    /// The view the window's own hit test finds at the middle of `control`.
    static func hit(_ control: NSView, in window: NSWindow) -> NSView? {
        let middle = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        guard let content = window.contentView else {
            return nil
        }
        // `hitTest(_:)` takes a point in the coordinates of the view's superview, which for the content view are the
        // window's own.
        return content.hitTest(middle)
    }

    /// A one-to-one conversation with Alice: the Voice Call segment and its chevron refuse the first click, and so does
    /// the Join pill while her call rings; the Threads tab beside them, the star, the bell, Find and the title take it.
    @Test func theCallControlsRefuseTheFirstClickWhileTheTabsAndOtherButtonsTakeIt() async throws {
        // Arrange
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let main = open.window
        let window = try #require(main.window)
        let header = main.header
        let threads = try #require(zip(header.tabs, HeaderTab.allCases).first { $0.1 == .threads }?.0)
        let others: [NSView] = [threads, header.star, header.bell, header.find, header.titleButton].filter { !$0.isHiddenOrHasHiddenAncestor }

        // Act
        let voice = Self.hit(header.callButton, in: window)
        let chevron = Self.hit(header.callChevron, in: window)
        let otherHits = others.map { Self.hit($0, in: window) }
        await open.session.calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "first-click"), in: open.rooms[0], age: .unknown(.notReportedByServer),
            sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) }
        header.layoutSubtreeIfNeeded()
        let join = Self.hit(header.callButton, in: window)
        await open.session.calls.registry.hangUp(in: open.rooms[0])
        await open.close()

        // Assert
        #expect(voice === header.callButton)
        #expect(voice?.acceptsFirstMouse(for: nil) == false)
        #expect(chevron === header.callChevron)
        #expect(chevron?.acceptsFirstMouse(for: nil) == false)
        #expect(join === header.callButton)
        #expect(join?.acceptsFirstMouse(for: nil) == false)
        #expect(others.contains { $0 === threads } && others.contains { $0 === header.titleButton }, "\(others)")
        #expect(others.count >= 3)
        for (control, found) in zip(others, otherHits) {
            #expect(found === control, "the hit test found \(String(describing: found)) for \(control)")
            #expect(found?.acceptsFirstMouse(for: nil) == true, "\(control) refuses the first click")
        }
    }
}
