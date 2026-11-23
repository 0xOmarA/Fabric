import AppKit
import FabricComponents
import Testing

/// A long selected filter keeps its disclosure at either trailing edge.
@MainActor
struct SearchFilterChipGalleryTests {
    /// The 352-point column gives either mark its full 9 points and 10 points of end padding.
    @Test(arguments: [false, true], [false, true])
    func aClampedFilterKeepsItsTrailingMark(rightToLeft: Bool, removal: Bool) throws {
        // Arrange
        let face = SearchFilterChipFace(
            metrics: .init(inset: 10, symbol: 13, symbolGap: 6, mark: 9, disclosureGap: 5, removalGap: 6, radius: 6, stroke: 1),
            font: .systemFont(ofSize: 13, weight: .semibold))
        let fullName = String(repeating: "Long selected conversation ", count: 6)
        let chip = CGRect(x: 96, y: 0, width: 352, height: 28)
        let end: SearchFilterChipFace.End = removal ? .removal : .disclosure

        // Act
        let slots = face.slots(words: fullName, end: end, in: chip, rightToLeft: rightToLeft)
        let mark = try #require(slots.mark)

        // Assert
        #expect(face.width(words: fullName, end: end) > chip.width)
        #expect(mark.width == 9)
        #expect(rightToLeft ? mark.minX - chip.minX == 10 : chip.maxX - mark.maxX == 10)
        #expect((rightToLeft ? slots.words.minX - mark.maxX : mark.minX - slots.words.maxX) == (removal ? 6 : 5))
        #expect(chip.contains(slots.words))
    }

    /// The truncated room label and disclosure both paint inside the chosen chip in each appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theLongRoomLabelAndDisclosureBothPaint(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let face = SearchFilterChipFace(
            metrics: .init(inset: 10, symbol: 13, symbolGap: 6, mark: 9, disclosureGap: 5, removalGap: 6, radius: 6, stroke: 1),
            font: .systemFont(ofSize: 13, weight: .semibold))
        let fullName = String(repeating: "Quarterly planning rooms ", count: 8)
        let chip = CGRect(x: 8, y: 8, width: 250, height: 28)
        let native = try #require(NSAppearance(named: appearance.appearance))
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 266, pixelsHigh: 44))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        let mark = NSImage(size: CGSize(width: 9, height: 9), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }

        // Act
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        native.performAsCurrentDrawingAppearance {
            face.draw(in: chip, words: fullName, end: .disclosure, images: (nil, mark), rightToLeft: false, ink: .white, fill: .blue, edge: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        try FrameGalleryPicture.write(bitmap, named: "long-room-filter-\(appearance)")
        let markSample = bitmap.colorAt(x: 243, y: 22)?.usingColorSpace(.sRGB)
        let labelSamples = (38..<225).flatMap { x in (14..<30).compactMap { bitmap.colorAt(x: x, y: $0)?.usingColorSpace(.sRGB) } }

        // Assert
        #expect(markSample.map { $0.redComponent > $0.blueComponent } == true)
        #expect(labelSamples.contains { $0.redComponent > 0.8 && $0.greenComponent > 0.8 && $0.blueComponent > 0.8 })
        #expect(bitmap.colorAt(x: 260, y: 22)?.alphaComponent == 0)
    }
}
