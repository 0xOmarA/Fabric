import AppKit
import FabricComponents
import QuartzCore
import Testing

/// The production stage and previews in offscreen call states.
@MainActor
@Suite(.serialized)
struct CallStageGalleryTests {
    /// Mini audio labels sit outside the portraits, at the compact 24 pt and 14 pt type roles.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func miniAudioNamesAreVisibleBelowThePortrait(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let portrait = NSView()
        let tile = CallParticipantTileView(
            role: .peer, nameFont: .systemFont(ofSize: 14), muteGlyph: nil, invitationGlyph: nil, avatarRadius: { _ in 8 },
            colours: { _ in CallParticipantColours(tile: .black, pill: .black, dim: .black, text: .white, badge: .white, badgeInk: .black) })
        tile.showPortrait { _ in portrait }
        tile.show(name: "Aster", muted: false, invited: false)
        let size = CGSize(width: 78, height: 102)

        // Act
        tile.compactIdentity = true
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tile })

        // Assert
        #expect(!tile.pill.isHidden)
        #expect(tile.pillWords.stringValue == "Aster" && tile.pillWords.font?.pointSize == 14)
        #expect(tile.pill.frame.height == 24)
        #expect(tile.pill.frame.maxY == portrait.frame.minY)
        #expect(portrait.frame.size == CGSize(width: 78, height: 78))
        #expect(abs(tile.pill.frame.midX - tile.bounds.midX) <= 0.5)
    }

    /// N28L-16: while the peer holds the call and their camera is off, the stage shows their avatar over "bob put the call
    /// on hold", and the name pill leaves the tile's corner, where it floated alone below the sentence; the same tile
    /// without a hold keeps its pill. Mistake: the pill stays at the corner while the held caption names the person.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aHeldPeersTileShowsNoNamePillBesideItsCaption(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 600, height: 420)
        let tiles = (0..<2).map { _ in
            let tile = CallParticipantTileView(
                role: .peer, nameFont: .systemFont(ofSize: 14), muteGlyph: nil, invitationGlyph: nil, avatarRadius: { _ in 8 },
                colours: { _ in CallParticipantColours(tile: .black, pill: .black, dim: .black, text: .white, badge: .white, badgeInk: .black) })
            tile.showPortrait { _ in NSView() }
            tile.show(name: "bob", muted: false, invited: false)
            return tile
        }

        // Act
        tiles[0].heldCaptionHeight = 18
        for tile in tiles {
            _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tile })
        }

        // Assert
        #expect(tiles[0].pill.isHidden, "the held tile's pill at \(tiles[0].pill.frame)")
        #expect(!tiles[1].pill.isHidden)
    }

    /// The reason still fits above the controls when it spans multiple lines.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theEndedReasonKeepsItsCompleteInstruction(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let stage = CallStageView(heldFont: .systemFont(ofSize: 13), endedFont: .systemFont(ofSize: 12)) { _ in
            (.black, .black, .white, .black.withAlphaComponent(0.35))
        }
        let text = "Aster’s identity changed, so Fabric stopped the call. Make sure it’s really them, then call again."
        let avatar = NSView()
        let size = CGSize(width: 388, height: 270)
        let area = CGRect(x: 0, y: 60, width: 388, height: 174)
        stage.addSubview(avatar)
        stage.addSubview(stage.endedReason)

        // Act
        stage.endedReason.stringValue = text
        stage.placeEndedContent(avatar: avatar, in: area, width: size.width)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in stage })

        // Assert
        #expect(stage.endedReason.frame.width == 356)
        #expect(stage.endedReason.frame.height >= 26)
        #expect(stage.endedReason.stringValue.hasSuffix("then call again."))
        #expect(avatar.frame.minY - stage.endedReason.frame.maxY == 10)
        #expect(area.contains(stage.endedReason.frame.union(avatar.frame)))
    }

    /// Replacing or removing the caption uses the same quick fade, without geometry changes.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func callCaptionReplacesItsWordsWithoutMoving(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let caption = CallOverlayView()
        let layer = CallCaptionRecordingLayer()
        caption.layer = layer
        caption.wantsLayer = true
        let label = NSTextField(labelWithString: "Call with Aster")
        let size = CGSize(width: 240, height: 30)
        label.frame = CGRect(origin: .zero, size: size)
        caption.addSubview(label)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in caption })
        let original = label.frame

        // Act
        caption.crossfadeCaption(duration: 0.15)
        label.stringValue = "Couldn't put the call on hold"
        let animation = try #require(layer.transition)

        // Assert
        #expect(layer.animationKey == CallOverlayView.captionFadeKey)
        #expect(animation.type == .fade && animation.duration == 0.15)
        #expect(caption.frame.size == size)
        #expect(label.frame == original)
    }

    /// Over a bright preview, the 20 pt caption has a dark enough centre for its white text.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sharingCaptionKeepsItsContrast(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let tile = CallPreviewTileView(caption: "Sharing Screen", font: .systemFont(ofSize: 12), radius: 8) { _ in
            (.white, .black, .black.withAlphaComponent(0.75), .white)
        }
        let picture = NSView()
        picture.wantsLayer = true
        picture.layer?.backgroundColor = NSColor.white.cgColor

        // Act
        tile.show(picture)
        let size = CGSize(width: 131, height: 82)
        let drawing = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tile })
        let caption = try #require(tile.sharingCapsule)
        let sample = try #require(drawing.colorAt(x: Int(caption.frame.minX + 4) * 2, y: 32)?.usingColorSpace(.sRGB))

        // Assert
        #expect(abs(caption.frame.midY - 66) <= 0.5)
        #expect(abs(caption.frame.midX - size.width / 2) <= 0.5)
        #expect(sample.redComponent < 0.46)
        #expect(caption.stringValue == "Sharing Screen")
    }
}


/// Captures the transition submitted to a layer that the gallery never puts on screen.
private final class CallCaptionRecordingLayer: CALayer {
    /// The scheduled transition.
    private(set) var transition: CATransition?
    /// The key used to schedule the transition.
    private(set) var animationKey: String?

    /// Records the Core Animation request at the point the view submits it.
    override func add(_ anim: CAAnimation, forKey key: String?) {
        transition = anim as? CATransition
        animationKey = key
    }
}
