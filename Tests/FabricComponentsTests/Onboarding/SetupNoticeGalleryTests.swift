import AppKit
import FabricComponents
import Testing

/// Setup's waiting, done, refusal, weather and callout rows keep their own measured layout.
@MainActor
struct SetupNoticeGalleryTests {
    /// A status line centres the spinner and sentence together, or the completed sentence alone.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func statusUsesTheMeasuredSpinnerClearance(_ appearance: ComponentGalleryAppearance, waiting: Bool) throws {
        // Arrange
        let label = self.label("Looking up example.org…")
        let spinner = waiting ? ProgressArcView(side: 12, variant: .tracked, animates: false, ink: { _ in .secondaryLabelColor }) : nil
        let row = SetupNoticeLayout.status(label, spinner: spinner, side: 12, lineHeight: 22, width: 400, centred: true)

        // Act
        let pixels = try #require(render(row, appearance: appearance))
        try SetupGalleryPNG.write(pixels, name: "setup-waiting-\(waiting)-\(appearance)")
        let left = spinner?.frame.minX ?? label.frame.minX

        // Assert
        #expect(row.kind == .notice && row.views.count == (waiting ? 2 : 1))
        #expect(abs((left + label.frame.maxX) / 2 - 200) <= 0.5)
        if let spinner {
            #expect(spinner.frame.size == CGSize(width: 12, height: 12))
            #expect(label.frame.minX - spinner.frame.maxX == 6)
        }
    }

    /// The triangle and wrapped sentence share a baseline, and the first remedy starts under the same text.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func weatherAndRefusalKeepTheirInkAlignment(_ appearance: ComponentGalleryAppearance, weather: Bool) throws {
        // Arrange
        let label = self.label("The server refused that answer.")
        let icon = RefusalTriangle.image()
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        retry.setFrameSize(CGSize(width: 52, height: 18))
        let row = SetupNoticeLayout.warning(
            label, image: icon, ink: weather ? .secondaryLabelColor : .systemPink, lineHeight: 18, font: .systemFont(ofSize: 13),
            width: 400, actions: weather ? [retry] : [])

        // Act
        let pixels = try #require(render(row, appearance: appearance))
        try SetupGalleryPNG.write(pixels, name: "setup-weather-\(weather)-\(appearance)")
        let triangle = try #require(row.views.first as? NSImageView)

        // Assert
        #expect(row.kind == .fieldLine && row.views.count == (weather ? 3 : 2))
        #expect(triangle.frame.minX == 1.5)
        #expect(triangle.frame.size == CGSize(width: 12, height: 10))
        #expect(label.frame.minX + label.inkInset == 17)
        if weather {
            #expect(retry.frame.minX == label.frame.minX)
            #expect(retry.frame.minY - label.frame.maxY == 8)
        }
    }

    /// The plain sentence and actions sit below the field pointer inside one measured callout.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func calloutKeepsItsPointerAndReadingOrder(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let ink = dark ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.12, alpha: 1)
        let label = SetupFormLabel(text: NSAttributedString(
            string: "This connection is unencrypted.", attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: ink]))
        let close = NSButton(title: "Change", target: nil, action: nil)
        close.isBordered = false
        close.attributedTitle = NSAttributedString(
            string: "Change", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink, .underlineStyle: NSUnderlineStyle.single.rawValue])
        close.setFrameSize(CGSize(width: 52, height: 18))
        let row = SetupNoticeLayout.callout(label, actions: [close], width: 400, lineHeight: 22) { _ in
            dark ? NSColor(srgbRed: 0.30, green: 0.24, blue: 0.12, alpha: 1)
                : NSColor(srgbRed: 0.99, green: 0.95, blue: 0.80, alpha: 1)
        }

        // Act
        let pixels = try #require(render(row, appearance: appearance))
        try SetupGalleryPNG.write(pixels, name: "setup-callout-\(appearance)")
        let plate = try #require(row.views.first as? SetupCalloutPlate)

        // Assert
        #expect(plate.pointerTip == CGPoint(x: 36, y: 0))
        #expect(plate.plateRect.minY == 10)
        #expect(label.frame.minY - plate.plateRect.minY == 7)
        #expect(label.frame.minX + label.inkInset == close.frame.minX)
        #expect(label.frame.maxY <= close.frame.minY)
        #expect(plate.subviews.first === label && plate.subviews.last === close)
    }

    /// An offscreen, top-down row at the production column measure.
    private func render(_ row: SetupRow, appearance: ComponentGalleryAppearance) -> NSBitmapImageRep? {
        let frame = CGRect(x: 0, y: 0, width: 400, height: row.height)
        let column = SetupColumnView(frame: frame)
        row.views.forEach(column.addSubview)
        row.place(frame)
        return ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in column }
    }

    /// A passive sample sentence with native wrapping.
    private func label(_ text: String) -> SetupFormLabel {
        SetupFormLabel(text: NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 15)]))
    }
}
