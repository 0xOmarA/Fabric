import AppKit
import FabricCore
import FabricVoIP
import Testing

@testable import FabricUI

/// The call chrome against Slack's huddle captures (`huddles/013`, `huddles/031`, `huddles/037`, `huddles/038`,
/// `huddles/049`): Slack's outlined headphones, its size glyph, its hollow screen glyph, where the large tiles sit, the
/// solid blue invitation card, the docked bar's parts and the invited badge, and the small window's one size.
@MainActor
@Suite
struct CallChromeLookTests {
    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    /// A call window over `facts`, never shown.
    private func makeWindow(_ facts: CallFacts) -> CallWindowController {
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels())
        return CallWindowController(room: facts.room, callViewController: controller) { _ in }
    }

    /// The opacity of `image` at `point`, given in points from its top leading corner, drawn at 4x.
    static func alpha(of image: NSImage?, at point: CGPoint) -> CGFloat {
        guard let image, image.size.width > 0 else {
            return 0
        }
        let scale: CGFloat = 4
        let drawn = NSImage(size: NSSize(width: image.size.width * scale, height: image.size.height * scale), flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        guard let data = drawn.tiffRepresentation, let rep = NSBitmapImageRep(data: data) else {
            return 0
        }
        let perPoint = CGFloat(rep.pixelsWide) / image.size.width
        return rep.colorAt(x: Int(point.x * perPoint), y: Int(point.y * perPoint))?.alphaComponent ?? 0
    }

    /// The point inside a leading ear cup of headphones `size` across, where Slack's cups are hollow and SF's filled:
    /// the cup's centre in `SlackGlyph.headphones`' 17 x 17.5 pt drawing.
    static func cupCentre(_ size: CGSize) -> CGPoint {
        CGPoint(x: size.width * 3 / 17, y: size.height * 13 / 17.5)
    }

    /// Every call surface draws Slack's headphones, an outline with hollow cups, at Slack's sizes: 13 x 13.5 pt before
    /// the large window's title, 11 x 11.5 pt before the small window's, 20 pt on the docked bar with its title 8 pt
    /// after them, and on the ring mirror's Accept.
    @Test func callSurfacesDrawSlacksOutlinedHeadphones() throws {
        // Arrange
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let controller = window.callViewController
        let bar = CallCapsuleView(name: UserText("Ava Chen"), face: .defaultAvatar(userID: "@ava:example.org"), duration: "1:02") { _ in }
        bar.frame = CGRect(x: 0, y: 0, width: 1200, height: CallCapsuleView.height)
        let mirror = RingMirrorView(
            content: RingMirrorContent(.test(.incoming)), name: UserText("Ava Chen"), face: .defaultAvatar(userID: "@ava:example.org")) { _ in }

        // Act
        let title = try #require(Self.titleImage(of: controller))
        controller.toggleSize()
        let smallTitle = try #require(Self.titleImage(of: controller))
        bar.layoutSubtreeIfNeeded()
        let accept = try #require(mirror.button(for: .answer)?.image)
        let images = [title, smallTitle, bar.glyph.image, accept].compactMap(\.self)

        // Assert
        #expect(title.size == CGSize(width: 13, height: 13.5) && smallTitle.size == CGSize(width: 11, height: 11.5))
        #expect(bar.glyph.image?.size.width == 20 && bar.title.frame.minX - bar.glyph.frame.maxX == 8)
        #expect(images.count == 4 && images.allSatisfy { $0.isTemplate })
        for image in images {
            #expect(Self.alpha(of: image, at: Self.cupCentre(image.size)) < 0.2, "a filled cup in \(image.size)")
        }
    }

    /// The title's glyph.
    static func titleImage(of controller: CallViewController) -> NSImage? {
        controller.view.subviews.compactMap { $0 as? CallTitleView }.first?.button.image
    }

    /// The size button draws Slack's glyph in its dim lilac grey (`callSizeGlyph`): a rounded rectangle 20 x 17.5 pt
    /// with its two wedges pointing in to the centre in the large window, 17 x 15 pt with them pointing out to the corners
    /// in the small one; the wedges are filled and the middle is clear.
    @Test func sizeButtonIsSlacksWedgedRectangle() throws {
        // Arrange
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let controller = window.callViewController
        controller.loadViewIfNeeded()

        // Act
        let large = try #require(controller.sizeButton.image)
        let largeTint = controller.sizeButton.contentTintColor
        controller.toggleSize()
        let small = try #require(controller.sizeButton.image)

        // Assert
        #expect(large.size == CGSize(width: 20, height: 17.5) && small.size == CGSize(width: 17, height: 15))
        #expect(largeTint == FabricColor.color(.callSizeGlyph) && controller.sizeButton.contentTintColor == FabricColor.color(.callSizeGlyph))
        #expect(Self.alpha(of: large, at: CGPoint(x: 13, y: 7)) > 0.5, "the large glyph's top wedge sits by the centre")
        #expect(Self.alpha(of: small, at: CGPoint(x: 13, y: 4)) > 0.5, "the small glyph's top wedge sits in its corner")
        #expect(Self.alpha(of: large, at: CGPoint(x: 10, y: 8.75)) < 0.2 && Self.alpha(of: small, at: CGPoint(x: 8.5, y: 7.5)) < 0.2)
    }

    /// The screen share control draws Slack's hollow monitor on a thin stem, 20 pt wide in the large window and 18 pt in
    /// the small one, its screen clear inside (SF's `display` fills it).
    @Test func screenShareDrawsSlacksHollowMonitor() throws {
        // Arrange
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let controller = window.callViewController
        let share = try #require(controller.circle(for: .screenShare))

        // Act
        let large = try #require(share.glyph.image)
        controller.toggleSize()
        let small = try #require(share.glyph.image)

        // Assert
        #expect(large.size == CGSize(width: 20, height: 19) && small.size == CGSize(width: 18, height: 16))
        #expect(Self.alpha(of: large, at: CGPoint(x: 10, y: 7)) < 0.2 && Self.alpha(of: small, at: CGPoint(x: 9, y: 6)) < 0.2)
        #expect(Self.alpha(of: large, at: CGPoint(x: 10, y: 16)) > 0.5, "the stem")
    }

    /// The large window's tiles sit as Slack's do (`huddles/013`: y 193 to 720 of 897): centred below the stage's 40 pt
    /// top row, so in a 1558 x 897 pt window the 528 pt tiles span y 192 to 720 from the window's top.
    @Test func largeTilesSitBelowTheStagesTopRow() {
        // Arrange
        let size = CGSize(width: 1558, height: 897)

        // Act
        let layout = CallWindowLayout(size: size, window: .large, controls: [77, 77, 47, 47], leave: 74, titleCentre: 16, bands: true)
        let tiles = CallWindowLayout.tiles(count: 2, in: layout.stage, window: .large)

        // Assert
        #expect(tiles.map(\.height) == [528, 528])
        #expect(tiles.allSatisfy { size.height - $0.maxY == 192 && size.height - $0.minY == 720 }, "\(tiles)")
    }

    /// The ring mirror is Slack's invitation card (`huddles/049`): a solid `ringCard` blue card with no glass anywhere
    /// in it, its sentence white, and Decline Slack's lighter blue Not Now (`ringDecline`).
    @Test func ringMirrorIsSlacksSolidBlueCard() throws {
        // Arrange
        let mirror = RingMirrorView(
            content: RingMirrorContent(.test(.incoming)), name: UserText("Ava Chen"), face: .defaultAvatar(userID: "@ava:example.org")) { _ in }
        mirror.appearance = NSAppearance(named: .darkAqua)

        // Act
        let fill = try #require(mirror.card.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
        let decline = try #require(mirror.button(for: .decline))

        // Assert
        #expect(FabricColor.components(of: fill, in: .dark) == FabricColor.resolved(.ringCard, in: .dark))
        #expect(mirror.card.frame == CGRect(origin: .zero, size: RingMirrorView.size))
        #expect(Self.glass(in: mirror).isEmpty)
        #expect(decline.look.fill == .ringDecline)
    }

    /// The glass views in `view`'s tree.
    static func glass(in view: NSView) -> [NSView] {
        view.subviews.flatMap { sub in (sub is NSGlassEffectView || sub is NSGlassEffectContainerView ? [sub] : []) + glass(in: sub) }
    }

    /// The chrome's details as Slack draws them: the docked bar has no microphone, only Show Call Window and Leave, in
    /// `callDockBar`, its pop-out's back square hatched; the large tiles' name pills are 32.5 pt tall, 9 pt in; the small
    /// tiles take their avatar's radius, so no band of the tile's fill shows round the avatar; the invited badge rounds
    /// only its bottom trailing corner; and the small window draws Slack's gradient bands, its control band running under
    /// the stage panel up to the title band.
    @Test func callChromeMatchesSlacksDetails() throws {
        // Arrange
        let bar = CallCapsuleView(name: UserText("Ava Chen"), face: .defaultAvatar(userID: "@ava:example.org"), duration: "1:02") { _ in }
        bar.appearance = NSAppearance(named: .aqua)
        let tile = CallParticipantTile(role: .peer)
        tile.frame = CGRect(x: 0, y: 0, width: 528, height: 528)
        tile.show(name: "Ava Chen", face: .defaultAvatar(userID: "@ava:example.org"), muted: false, invited: true)
        let small = CallParticipantTile(role: .me)
        small.frame = CGRect(x: 0, y: 0, width: 78, height: 78)
        small.show(name: "You", face: .defaultAvatar(userID: "@me:example.org"), muted: false, invited: false)
        let window = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))

        // Act
        tile.layoutSubtreeIfNeeded()
        small.layoutSubtreeIfNeeded()
        let buttons = bar.subviews.compactMap { $0 as? NSButton }.compactMap { $0.identifier?.rawValue }
        let barFill = try #require(bar.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
        let popOut = try #require(bar.showWindowButton.image)
        let hatch = (0..<Int(popOut.size.width * 2)).map { Self.alpha(of: popOut, at: CGPoint(x: CGFloat($0) / 2, y: popOut.size.height - 4)) > 0.5 }
        let hatchStrokes = zip(hatch, hatch.dropFirst()).filter { !$0 && $1 }.count
        let badge = tile.badge.bounds
        let shape = tile.badge.shape
        let bands = window.callViewController.drawnBands

        // Assert
        #expect(buttons == ["callCapsule.showWindow", CallControl.hangUp.rawValue], "\(buttons)")
        #expect(FabricColor.components(of: barFill, in: .light) == FabricColor.resolved(.callDockBar, in: .light))
        #expect(hatchStrokes >= 3, "the back square's visible part is hatched: \(hatch)")
        #expect(tile.pill.frame.height == 32.5 && tile.pill.frame.minX == 9 && tile.pill.frame.minY == 9)
        #expect(small.layer?.cornerRadius == FabricMetric.avatarRadius(side: 78))
        #expect(shape.contains(CGPoint(x: badge.maxX - 0.5, y: badge.maxY - 0.5)) && shape.contains(CGPoint(x: badge.minX + 0.5, y: badge.minY + 0.5)))
        #expect(!shape.contains(CGPoint(x: badge.maxX - 0.5, y: badge.minY + 0.5)), "the bottom trailing corner is rounded")
        #expect(bands.title.height == CallWindowLayout.smallTitleBand && bands.controls == CGRect(x: 0, y: 0, width: 388, height: 240))
    }

    /// The small window has one size and so no resizable edges: `.resizable` is off, so no resize cursor shows on edges
    /// that resize nothing; the size button's large window is resizable again, and the small window it switches back to
    /// drops the style once more.
    @Test func smallWindowHasNoResizableEdges() throws {
        // Arrange
        let window = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let panel = try #require(window.window)
        let controller = window.callViewController

        // Act
        let small = (resizable: panel.styleMask.contains(.resizable), size: controller.windowSize, fixed: panel.contentMinSize == panel.contentMaxSize)
        controller.sizeButton.performClick(nil)
        let large = (resizable: panel.styleMask.contains(.resizable), size: controller.windowSize)
        controller.sizeButton.performClick(nil)
        let back = (resizable: panel.styleMask.contains(.resizable), size: controller.windowSize)

        // Assert
        #expect(small.size == .small && small.fixed && !small.resizable)
        #expect(large.size == .large && large.resizable)
        #expect(back.size == .small && !back.resizable)
    }
}
