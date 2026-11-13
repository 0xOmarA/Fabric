import AppKit
import FabricAppRole
import FabricTestScratchTesting
import FabricUI
import Testing

/// In the app's real main window, whose content view is flipped, the sign-in page's controls are what a click at
/// their middle reaches (`windowHit(at:)`), so their hover and pointing hand (`PointerHover`, DESIGN 3.22.2 "Hover,
/// press and pointer") follow the pointer there: step 1's Continue and its server field.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SetupPointerHitTests {
    @Test func signInControlsAreWhatAClickAtTheirMiddleReachesInTheRealWindow() async throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let controller = try #require(composition.window)
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        let page = try #require(controller.signInPage)
        let views = Self.descendants(of: page.view)
        let primary = try #require(views.compactMap { $0 as? SetupPrimaryButton }.first)
        let box = try #require(views.compactMap { $0 as? SetupFieldBox }.first)

        // Act
        let primaryMiddle = primary.convert(CGPoint(x: primary.bounds.midX, y: primary.bounds.midY), to: nil)
        let boxMiddle = box.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), to: nil)
        let primaryHit: Bool = if case .view(let hit) = primary.windowHit(at: primaryMiddle) { hit.isDescendant(of: primary) } else { false }
        let boxHit: Bool = if case .view(let hit) = box.windowHit(at: boxMiddle) { hit.isDescendant(of: box) } else { false }
        let reached = primary.receivesClick(at: primaryMiddle)
        let beside = primary.receivesClick(at: CGPoint(x: primaryMiddle.x, y: primaryMiddle.y + primary.bounds.height))
        let flipped = window.contentView?.isFlipped
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(flipped == true, "the real window's content view is flipped")
        #expect(primaryHit, "a click at Continue's middle reaches Continue")
        #expect(boxHit, "a click at the server field's middle reaches its box")
        #expect(reached)
        #expect(!beside, "a point a button's height away is not Continue")
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
