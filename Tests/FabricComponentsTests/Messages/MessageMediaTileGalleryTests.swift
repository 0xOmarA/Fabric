import AppKit
import FabricComponents
import Testing

/// Transcript media keeps its reserved rectangle through placeholder, play and failure states.
@MainActor
struct MessageMediaTileGalleryTests {
    /// Full and compact tiles fit the controls appropriate to each media state.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func contentsFitTheReservedTile(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 466, height: 166)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let waiting = Tile(frame: CGRect(x: 12, y: 12, width: 140, height: 142))
        let failed = Tile(frame: CGRect(x: 164, y: 88, width: 62, height: 66))
        let video = Tile(frame: CGRect(x: 238, y: 12, width: 106, height: 142))
        let still = Tile(frame: CGRect(x: 356, y: 12, width: 98, height: 142))
        for tile in [waiting, failed, video, still] { host.addSubview(tile.view) }
        waiting.glyph.image = Self.symbol("photo.fill", size: MessageMediaTile.photoGlyph)
        waiting.title.stringValue = "Library entrance"
        waiting.detail.stringValue = "4.5 MB"
        waiting.action.title = "Load"
        waiting.action.image = Self.symbol("arrow.down.to.line", size: MessageMediaTile.actionGlyph)
        failed.title.stringValue = "Couldn’t load the picture"
        failed.glyph.image = Self.symbol("exclamationmark.triangle", size: MessageMediaTile.failureGlyph)
        failed.action.title = "Try Again"
        failed.action.image = Self.symbol("arrow.clockwise", size: MessageMediaTile.actionGlyph)
        let mark = VideoPlayMarkView(frame: .zero, image: Self.symbol("play.fill", size: VideoPlayMarkView.glyphSize)) { _ in
            (.black.withAlphaComponent(0.62), .white)
        }
        let playOnce = MessagePicturePlayButton(image: Self.symbol("play.fill", size: MessagePicturePlayButton.glyph), ink: .white, tooltip: "Play") {
            .black.withAlphaComponent(0.62)
        }
        video.view.addSubview(mark)
        still.view.addSubview(playOnce)
        video.duration.stringValue = "1:09"
        video.fileSize.stringValue = "8 MB"
        video.duration.isHidden = false
        video.fileSize.isHidden = false
        video.action.isHidden = true
        still.action.isHidden = true

        // Act
        MessageMediaTile.placePlaceholder(in: waiting.view.bounds, glyph: waiting.glyph, title: waiting.title, detail: waiting.detail, action: waiting.action)
        MessageMediaTile.placePlaceholder(in: failed.view.bounds, glyph: failed.glyph, title: failed.title, detail: failed.detail, action: failed.action)
        MessageMediaTile.placeVideo(in: video.view.bounds, play: mark, duration: video.duration, size: video.fileSize, rightToLeft: false)
        let imageSize = CGSize(width: 96, height: 142)
        let frame = MessageMediaTile.pictureFrame(imageSize: imageSize, available: imageSize, in: still.view.bounds, rightToLeft: false)
        MessageMediaTile.place(picture: still.picture, in: frame)
        MessageMediaTile.placeAnimationControl(playOnce, in: still.view.bounds)
        still.picture.isHidden = false
        still.picture.backgroundColor = NSColor(srgbRed: 0.28, green: 0.47, blue: 0.46, alpha: 1).cgColor
        let native = try #require(NSAppearance(named: appearance.appearance))
        for tile in [waiting, failed, video, still] { tile.apply(appearance: native, showsPicture: tile === still) }
        host.wantsLayer = true
        native.performAsCurrentDrawingAppearance { host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try MessageGalleryPictures.save(bitmap, as: "message-media-tile-\(appearance)")

        // Assert
        #expect(!waiting.title.isHidden && !waiting.detail.isHidden && !waiting.glyph.isHidden)
        #expect(waiting.view.bounds.contains(waiting.action.frame) && waiting.action.imagePosition == .imageLeading)
        #expect(failed.title.isHidden && failed.glyph.isHidden && failed.action.imagePosition == .imageOnly)
        #expect(failed.view.bounds.contains(failed.action.frame))
        #expect(!mark.frame.intersects(video.duration.frame) && !mark.frame.intersects(video.fileSize.frame))
        #expect(video.fileSize.frame.maxX < video.duration.frame.minX)
        #expect(still.picture.frame == CGRect(x: 0, y: 0, width: 96, height: 142) && still.view.layer?.borderWidth == 0)
        #expect(playOnce.frame == CGRect(x: 68, y: 6, width: 24, height: 24))
    }

    /// The play circle over a still animated picture shows the pointer resting on it in its own fill, in light and dark,
    /// and goes back to rest when the pointer leaves (B-94: in dark nothing of the 24 pt circle changed until a press).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func thePlayCircleShowsThePointerOnIt(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let side = MessagePicturePlayButton.side
        let host = NSView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(srgbRed: 0.28, green: 0.47, blue: 0.46, alpha: 1).cgColor
        let play = MessagePicturePlayButton(image: Self.symbol("play.fill", size: MessagePicturePlayButton.glyph), ink: .white, tooltip: "Play") {
            .black.withAlphaComponent(0.5)
        }
        host.addSubview(play)
        let entered = try #require(Self.crossing())
        let exited = try #require(Self.crossing())
        let rest = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Act
        play.mouseEntered(with: entered)
        let hovered = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })
        play.mouseExited(with: exited)
        let left = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(Self.changed(from: rest, to: hovered) > rest.pixelsWide * rest.pixelsHigh / 4)
        #expect(Self.changed(from: rest, to: left) == 0)
    }

    /// A pointer move at the view's origin, standing for a crossing of the circle's edge.
    private static func crossing() -> NSEvent? {
        NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    }

    /// The pixels whose colour moved by more than 1/16 in any channel from `before` to `after`.
    private static func changed(from before: NSBitmapImageRep, to after: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<min(before.pixelsHigh, after.pixelsHigh) {
            for x in 0..<min(before.pixelsWide, after.pixelsWide) {
                guard let old = before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let new = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                let moved = [old.redComponent - new.redComponent, old.greenComponent - new.greenComponent, old.blueComponent - new.blueComponent]
                if moved.contains(where: { abs($0) > 1.0 / 16 }) {
                    count += 1
                }
            }
        }
        return count
    }

    /// A symbol with the same native point-scale entry point as the transcript.
    private static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }

    /// Mounts the measured native parts without starting a media request.
    @MainActor
    private final class Tile {
        /// The backing plate.
        let view: NSView
        /// The delivered picture.
        let picture = CALayer()
        /// The placement's loading or failure symbol.
        let glyph = MessageMediaTile.glyph()
        /// The main status line.
        let title = MessageMediaTile.label(font: .systemFont(ofSize: 13))
        /// The file size for a picture waiting for a manual load.
        let detail = MessageMediaTile.label(font: .systemFont(ofSize: 13))
        /// The optional load or retry command.
        let action = NSButton()
        /// The video's duration.
        let duration = MessageMediaTile.badge(font: .systemFont(ofSize: 11), ink: .white)
        /// The video's size before its image arrives.
        let fileSize = MessageMediaTile.badge(font: .systemFont(ofSize: 11), ink: .white)

        /// Starts with the same native tile layers and labels as the transcript.
        init(frame: CGRect) {
            view = NSView(frame: frame)
            view.wantsLayer = true
            MessageMediaTile.install(on: view.layer, picture: picture)
            action.bezelStyle = .push
            action.controlSize = .small
            for child in [title, detail, glyph, action, duration, fileSize] { view.addSubview(child) }
        }

        /// The four semantic colours resolved against the host's current appearance.
        func apply(appearance: NSAppearance, showsPicture: Bool) {
            MessageMediaTile.apply(
                to: view.layer, picture: picture, glyph: glyph, labels: [title, detail], badges: [duration, fileSize],
                showsPicture: showsPicture, appearance: appearance
            ) {
                .init(fill: .controlBackgroundColor, border: .separatorColor, metadata: .secondaryLabelColor, badge: .black.withAlphaComponent(0.62))
            }
        }
    }
}
