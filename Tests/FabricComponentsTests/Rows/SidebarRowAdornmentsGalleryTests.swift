import AppKit
import FabricComponents
import Testing

/// The compact group count and decorative sidebar marks share the row's fitted geometry.
@MainActor
struct SidebarRowAdornmentsGalleryTests {
    /// The count's entire field is opaque over a strongly coloured person picture.
    @Test(arguments: [20.0, 36.0], ComponentGalleryAppearance.allCases)
    func theChipStaysAboveThePortrait(side points: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let side = CGFloat(points)
        let pictureSide = GroupCountGlyph.portraitSide(in: side)
        let size = CGSize(width: 200, height: side + 12)
        let dark = appearance == .dark || appearance == .increasedDark
        let fieldInk: NSColor = dark ? NSColor(srgbRed: 0.13, green: 0.08, blue: 0.15, alpha: 1) : .white
        let numberInk: NSColor = dark ? .white : NSColor(srgbRed: 0.19, green: 0.04, blue: 0.22, alpha: 1)
        let root = ActivityCardField(fill: dark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.95, alpha: 1))
        let portrait = NSView(frame: CGRect(x: 0, y: 0, width: pictureSide, height: pictureSide))
        portrait.wantsLayer = true
        portrait.layer?.backgroundColor = NSColor(srgbRed: 0.90, green: 0.30, blue: 0.35, alpha: 1).cgColor
        let glyph = GroupCountGlyph(side: side, portrait: portrait, font: .monospacedDigitSystemFont(ofSize: GroupCountGlyph.digitSize(in: side), weight: .semibold))
        let name = RowLabel()
        name.stringValue = "Reading circle"
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.textColor = dark ? .white : .black

        // Act
        glyph.frame.origin = CGPoint(x: 16, y: 6)
        glyph.setPalette(chip: fieldInk, digits: numberInk)
        glyph.setCountText("3")
        root.addSubview(glyph)
        name.frame = CGRect(x: 26 + side, y: (size.height - 18) / 2, width: 112, height: 18)
        root.addSubview(name)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try RowsGalleryArtifact.write(bitmap, named: "sidebar-group-chip-\(Int(side))", appearance: appearance)
        let x = Int(2 * (16 + glyph.chipFrame.minX + 3))
        let y = Int(2 * (6 + glyph.chipFrame.minY + 4))
        let overlap = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        let expected = try #require(fieldInk.usingColorSpace(.sRGB))

        // Assert
        #expect(pictureSide == (side == 20 ? 14 : 25))
        #expect(glyph.chipFrame.size == CGSize(width: side == 20 ? 13 : 23, height: side == 20 ? 13 : 23))
        #expect(abs(overlap.redComponent - expected.redComponent) < 0.05)
        #expect(abs(overlap.greenComponent - expected.greenComponent) < 0.05)
        #expect(abs(overlap.blueComponent - expected.blueComponent) < 0.05)
        #expect(Self.contrast(numberInk, over: overlap) >= 4.5)
    }

    /// Section disclosure points toward the name, and drag feedback does not intercept native input.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func disclosureAndDropFeedbackStayOutsideTheHitPath(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: 88)
        let dark = appearance == .dark || appearance == .increasedDark
        let root = ActivityCardField(fill: dark ? NSColor(white: 0.15, alpha: 1) : NSColor(white: 0.95, alpha: 1))
        let ink: NSColor = dark ? .white : .black
        let drop = SidebarDropLayerView()
        drop.fill = NSColor.systemIndigo.withAlphaComponent(0.22)
        let rule = SidebarDropLayerView()
        rule.fill = .systemIndigo
        let open = SectionCaretView()
        let closed = SectionCaretView()
        let mirrored = SectionCaretView()

        // Act
        drop.frame = CGRect(x: 8, y: 0, width: 184, height: 28)
        rule.frame = SidebarDropLayerView.insertionFrame(in: CGRect(origin: .zero, size: size), at: 1, inset: 8)
        root.addSubview(drop)
        root.addSubview(rule)
        for (index, pair) in [(open, "Rooms"), (closed, "Favourites"), (mirrored, "Example")].enumerated() {
            let centre = 72 - CGFloat(index) * 28
            pair.0.frame.origin = CGPoint(x: index == 2 ? 173 : 17, y: centre - 5)
            pair.0.colour = ink
            let label = RowLabel()
            label.stringValue = pair.1
            label.textColor = ink
            label.alignment = index == 2 ? .right : .left
            label.frame = CGRect(x: 36, y: centre - 9, width: 124, height: 18)
            root.addSubview(pair.0)
            root.addSubview(label)
        }
        closed.pointsAhead = true
        mirrored.pointsAhead = true
        mirrored.userInterfaceLayoutDirection = .rightToLeft
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try RowsGalleryArtifact.write(bitmap, named: "sidebar-caret-and-drop-feedback", appearance: appearance)

        // Assert
        #expect(rule.frame == CGRect(x: 8, y: 0, width: 184, height: 2))
        #expect(open.bounds.size == CGSize(width: 10, height: 10))
        #expect(!open.pointsAhead && closed.pointsAhead && mirrored.pointsAhead)
        #expect(open.hitTest(CGPoint(x: 5, y: 5)) == nil)
        #expect(drop.hitTest(CGPoint(x: 70, y: 18)) == nil && rule.hitTest(CGPoint(x: 70, y: 1)) == nil)
    }

    /// WCAG relative luminance of the actual chip and foreground in sRGB.
    private static func contrast(_ first: NSColor, over second: NSColor) -> CGFloat {
        func luminance(_ colour: NSColor) -> CGFloat {
            let rgb = colour.usingColorSpace(.sRGB) ?? .black
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { value in
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return zip(channels, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
        }
        let a = luminance(first)
        let b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// A person's fold turns the caret through 90° (B-24): down, halfway, toward the name, and mirrored toward the name;
    /// with no time to turn, as under Reduce Motion, it swaps at once.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theCaretTurnsThroughAQuarter(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 120, height: 28)
        let dark = appearance == .dark || appearance == .increasedDark
        let root = ActivityCardField(fill: dark ? NSColor(white: 0.15, alpha: 1) : NSColor(white: 0.95, alpha: 1))
        let carets = (0..<4).map { _ in SectionCaretView() }
        let swapped = SectionCaretView()

        // Act
        for (index, caret) in carets.enumerated() {
            caret.colour = dark ? .white : .black
            caret.frame.origin = CGPoint(x: 12 + CGFloat(index) * 28, y: 9)
            root.addSubview(caret)
        }
        carets[1].turn = 0.5
        carets[2].pointsAhead = true
        carets[3].userInterfaceLayoutDirection = .rightToLeft
        carets[3].pointsAhead = true
        swapped.point(ahead: true, turningFor: 0)
        let swappedTurn = swapped.turn
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try RowsGalleryArtifact.write(bitmap, named: "sidebar-caret-turn", appearance: appearance)

        // Assert
        #expect(carets.map(\.turn) == [0, 0.5, 1, 1])
        #expect(swappedTurn == 1 && swapped.pointsAhead)
    }
}
