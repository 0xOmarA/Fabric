import AppKit
import FabricComponents
import Testing

/// Renders the call's noninteractive device information on the native menu's neutral backdrop.
@MainActor
struct CallDeviceMenuGalleryTests {
    /// A static fact, selected default or explanation in the native menu.
    enum Status: String, CaseIterable, Sendable {
        /// The Mac currently chooses microphone input.
        case microphone = "System default microphone"
        /// The Mac currently chooses the sound output.
        case speaker = "System default speaker"
        /// The retained camera is absent and default is selected.
        case savedCamera = "Saved camera is disconnected"
        /// There are no cameras in the available list.
        case noCameras = "No cameras found"
        /// Where to change the audio devices the call uses.
        case audioSettings = "Change audio devices in System Settings → Sound"

        /// Only a current system audio default has a checkmark.
        var checked: Bool { self == .microphone || self == .speaker }
    }

    /// Every status stays readable in each appearance without becoming a menu command.
    @Test(arguments: Status.allCases, ComponentGalleryAppearance.allCases)
    func nativeDeviceStatusesUseReadableInk(_ status: Status, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = status.rawValue
        let checked = status.checked
        let item = CallMenuStatusRow.item(title, checked: checked)
        let row = try #require(item.view)
        let dark = appearance == .dark || appearance == .increasedDark
        let shade: CGFloat = dark ? 0.125 : 0.96
        let host = NSView(frame: row.frame)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(srgbRed: shade, green: shade, blue: shade, alpha: 1).cgColor
        host.addSubview(row)

        // Act
        let image = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(image.representation(using: .png, properties: [:]))
            let file = "call-menu-\(status.rawValue.replacingOccurrences(of: " ", with: "-"))-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
        }
        let textContrast = Self.peakContrast(in: image, x: 60..<111, background: shade)
        let checkContrast = Self.peakContrast(in: image, x: 24..<48, background: shade)
        let trailingContrast = Self.peakContrast(in: image, x: (image.pixelsWide - 16)..<image.pixelsWide, background: shade)

        // Assert
        #expect(item.action == nil && !item.isEnabled && item.state == (checked ? .on : .off))
        #expect(row.accessibilityLabel() == title && row.accessibilityRole() == .staticText)
        #expect(row.frame.height == 22)
        #expect(textContrast >= 4.5)
        #expect((checkContrast >= 4.5) == checked)
        #expect(trailingContrast < 1.2, "the line reaches the row's trailing margin: \(trailingContrast)")
    }

    /// A native menu starts below the painted call stage in both view-coordinate orientations.
    @Test(arguments: [false, true])
    func theMenuClearsTheStage(_ flipped: Bool) {
        // Arrange
        let trigger = CGRect(x: 0, y: 0, width: 24, height: 24)
        let stage = CGRect(x: -75, y: flipped ? -237 : -9, width: 388, height: 270)

        // Act
        let origin = CallMenuPlacement.origin(anchor: trigger, stage: stage, flipped: flipped)

        // Assert
        #expect(origin == CGPoint(x: 0, y: flipped ? 37 : -13))
    }

    /// The highest contrast in the text's center or the checkmark's measured slot.
    private static func peakContrast(in image: NSBitmapImageRep, x: Range<Int>, background: CGFloat) -> CGFloat {
        let paper = linear(background)
        var peak: CGFloat = 1
        for x in x {
            for y in 7..<37 {
                guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let ink = 0.2126 * linear(colour.redComponent) + 0.7152 * linear(colour.greenComponent) + 0.0722 * linear(colour.blueComponent)
                peak = max(peak, (max(paper, ink) + 0.05) / (min(paper, ink) + 0.05))
            }
        }
        return peak
    }

    /// The linearized sRGB component for the contrast calculation.
    private static func linear(_ component: CGFloat) -> CGFloat {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
}
