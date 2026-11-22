import AppKit
import FabricComponents
import Testing

/// The unread banner and the rows it covers at both resting landings.
@MainActor
struct UnreadBannerClearanceGalleryTests {
    /// The preceding row clips while the New line clears the glass, even when the live end limits the landing.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func theUnreadBandKeepsItsGlassAndMarkerClear(appearance: ComponentGalleryAppearance, atLiveEnd: Bool) throws {
        // Arrange
        let viewport = CGRect(x: 0, y: 0, width: 456, height: 180)
        let preceding = CGRect(x: 0, y: -14, width: viewport.width, height: 52)
        let band = UnreadBannerClearance.frame(in: viewport, height: 28, gap: 8, flipped: true)
        let rest = UnreadBannerClearance.markerOffset(height: 28, gap: 8)
        let marker = atLiveEnd ? 87 : rest
        let joined = CGRect(x: 64, y: 60, width: 260, height: 16)

        // Act
        let covered = try #require(UnreadBannerClearance.coveredBand(in: viewport, markerTop: marker, height: 28, gap: 8, atLiveEnd: atLiveEnd))
        let maskFrame = UnreadBannerClearance.coverFrame(in: viewport, height: preceding.maxY, flipped: true)
        let image = try #require(ComponentGallery.bitmap(size: viewport.size, appearance: appearance) { _ in
            let host = NSView(frame: viewport)
            host.addSubview(MessageGalleryPictures.panel(viewport))
            host.addSubview(Self.label("Previously read", frame: preceding, in: viewport.height))
            if atLiveEnd {
                host.addSubview(Self.label("A member joined the conversation", frame: joined, in: viewport.height))
            }
            let cover = UnreadBannerCoverView(fill: .windowBackgroundColor)
            cover.frame = Self.rect(maskFrame, in: viewport.height)
            host.addSubview(cover)
            host.addSubview(MessageGalleryPictures.panel(Self.rect(band, in: viewport.height), fill: .controlBackgroundColor, radius: 14, edge: true))
            let words = CGRect(x: band.minX + 12, y: band.minY + 5, width: 265, height: 18)
            let action = CGRect(x: band.maxX - 102, y: words.minY, width: 90, height: words.height)
            host.addSubview(Self.label("12 new messages", frame: words, in: viewport.height))
            host.addSubview(Self.label("Mark as Read", frame: action, in: viewport.height))
            let line = CGRect(x: 0, y: marker + 8, width: 414, height: 1)
            host.addSubview(MessageGalleryPictures.panel(Self.rect(line, in: viewport.height), fill: .systemRed))
            let new = Self.label("New", frame: CGRect(x: 420, y: marker, width: 36, height: 16), in: viewport.height)
            new.textColor = .systemRed
            host.addSubview(new)
            return host
        })

        try MessageGalleryPictures.save(image, as: "unread-\(atLiveEnd ? "short-tail" : "landing")-\(appearance)")

        // Assert
        #expect(band == CGRect(x: 16, y: 8, width: 424, height: 28))
        #expect(covered.intersects(preceding) && covered.height == 44 && !covered.intersects(joined))
        #expect(maskFrame.contains(band) && maskFrame.maxY == preceding.maxY)
        #expect(!maskFrame.intersects(joined))
        #expect(rest - band.maxY == 8)
        #expect(UnreadBannerClearance.coveredBand(in: viewport, markerTop: rest + 12, height: 28, gap: 8, atLiveEnd: false) == nil)
        #expect(image.pixelsHigh == 360)
    }

    /// A window-wide invalidation changes pixels only within the cover's frame.
    @Test func theUnreadCoverOnlyPaintsWithinItsFrame() throws {
        // Arrange
        let viewport = CGRect(x: 0, y: 0, width: 120, height: 80)
        let frame = UnreadBannerClearance.coverFrame(in: viewport, height: 20, flipped: false)

        // Act
        let before = try Self.unreadCoverProbe(viewport: viewport, cover: nil)
        let after = try Self.unreadCoverProbe(viewport: viewport, cover: frame)
        let previousTop = try DatePillTests.pixel(in: before, x: 30, y: 20)
        let coveredTop = try DatePillTests.pixel(in: after, x: 30, y: 20)
        let previousBelow = try DatePillTests.pixel(in: before, x: 30, y: 100)
        let visibleBelow = try DatePillTests.pixel(in: after, x: 30, y: 100)

        // Assert
        #expect(coveredTop != previousTop)
        #expect(visibleBelow == previousBelow)
    }

    /// The New line's label, which overhangs its row into the covered band, shows whole through the cover's notch while
    /// the rest of the band stays covered.
    @Test func theNewLabelShowsThroughTheCover() throws {
        // Arrange
        let viewport = CGRect(x: 0, y: 0, width: 120, height: 80)
        let frame = UnreadBannerClearance.coverFrame(in: viewport, height: 20, flipped: false)
        let notch = CGRect(x: 80, y: 0, width: 30, height: 8)

        // Act
        let covered = try Self.unreadCoverProbe(viewport: viewport, cover: frame)
        let notched = try Self.unreadCoverProbe(viewport: viewport, cover: frame, notch: notch)
        let underLabel = try DatePillTests.pixel(in: notched, x: 190, y: 36)
        let besideLabel = try DatePillTests.pixel(in: notched, x: 30, y: 36)

        // Assert
        #expect(underLabel != (try DatePillTests.pixel(in: covered, x: 190, y: 36)))
        #expect(underLabel == (try DatePillTests.pixel(in: covered, x: 30, y: 100)))
        #expect(besideLabel == (try DatePillTests.pixel(in: covered, x: 30, y: 36)))
    }

    /// Renders a coloured transcript with the same cover used in the window.
    private static func unreadCoverProbe(viewport: CGRect, cover: CGRect?, notch: CGRect = .null) throws -> NSBitmapImageRep {
        try #require(ComponentGallery.bitmap(size: viewport.size, appearance: .light) { _ in
            let host = NSView(frame: viewport)
            let transcript = NSBox(frame: viewport)
            transcript.boxType = .custom
            transcript.borderWidth = 0
            transcript.fillColor = .systemRed
            host.addSubview(transcript)
            if let cover {
                let view = UnreadBannerCoverView(fill: .white)
                view.frame = cover
                view.notch = notch
                host.addSubview(view)
            }
            return host
        })
    }

    /// Shows a gallery label at the measured rectangle.
    private static func label(_ title: String, frame: CGRect, in height: CGFloat) -> NSTextField {
        let view = NSTextField(labelWithString: title)
        view.frame = rect(frame, in: height)
        return view
    }

    /// Converts measured top-down rows into the offscreen AppKit fixture.
    private static func rect(_ measured: CGRect, in height: CGFloat) -> CGRect {
        CGRect(x: measured.minX, y: height - measured.maxY, width: measured.width, height: measured.height)
    }
}
