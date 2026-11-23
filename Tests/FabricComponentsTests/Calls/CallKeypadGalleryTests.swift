import AppKit
import FabricComponents
import Testing

/// The production keypad renders at its measured size in every appearance.
@MainActor
struct CallKeypadGalleryTests {
    /// The visible keys keep their reach and padding while their accessibility names act on the supplied callbacks.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theTelephoneGridMeasuresAndActivatesOneKey(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        var pressed: [Character] = []
        let keys = "123456789*0#".map { character in
            CallKeypadKey(character, spoken: character == "*" ? "Star" : nil) { pressed.append(character) }
        }
        let host = NSView(frame: CGRect(origin: .zero, size: CGSize(width: 206, height: 268)))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.systemPurple.cgColor
        let band = NSView(frame: CGRect(x: 0, y: 0, width: host.bounds.width, height: 76))
        band.wantsLayer = true
        band.layer?.backgroundColor = NSColor.systemRed.cgColor
        host.addSubview(band)
        let isDark = appearance == .dark || appearance == .increasedDark
        let shade: CGFloat = isDark ? 0.13 : 1
        let fill = NSColor(srgbRed: shade, green: shade, blue: shade, alpha: 1)
        let keypad = CallKeypadView(
            keys: keys, title: "Keypad", font: .monospacedDigitSystemFont(ofSize: 22, weight: .regular),
            background: { _ in fill }
        ) { ActionButtonView() }
        keypad.frame = host.bounds
        host.addSubview(keypad)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 206, height: 268), appearance: appearance) { _ in host })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let file = "call-keypad-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
        }
        let one = try #require(keypad.key("1"))
        let two = try #require(keypad.key("2"))
        let star = try #require(keypad.key("*"))
        one.performClick(nil)
        star.performClick(nil)

        // Assert
        #expect(bitmap.pixelsWide == 412 && bitmap.pixelsHigh == 536)
        #expect(one.frame.size == CGSize(width: 52, height: 52))
        #expect(two.convert(two.bounds, to: keypad).minX - one.convert(one.bounds, to: keypad).maxX == 10)
        #expect(one.convert(one.bounds, to: keypad).minX == 15)
        #expect(star.accessibilityLabel() == "Star")
        #expect(keypad.accessibilityLabel() == "Keypad")
        #expect(pressed == ["1", "*"])
        let field = try #require(bitmap.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        for y in [40, 260, 490] {
            let pixel = try #require(bitmap.colorAt(x: 142, y: y)?.usingColorSpace(.sRGB))
            #expect(abs(pixel.redComponent - pixel.greenComponent) < 0.015)
            #expect(abs(pixel.blueComponent - pixel.greenComponent) < 0.015)
            #expect(abs(pixel.greenComponent - field.greenComponent) < 0.015 && pixel.alphaComponent == 1)
        }
    }
    /// Tab enters the native key loop and Cancel dismisses from a focused key without emitting a tone.
    @Test func tabAndCancelStayInsideTheKeypad() throws {
        // Arrange
        var tones = 0
        var cancellations = 0
        let keys = "123456789*0#".map { glyph in CallKeypadKey(glyph) { tones += 1 } }
        let keypad = CallKeypadView(keys: keys, title: "Keypad", font: .monospacedDigitSystemFont(ofSize: 22, weight: .regular),
                                   background: { _ in .windowBackgroundColor }, cancel: { cancellations += 1 }) {
            ActionButtonView()
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 206, height: 268), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = keypad
        let first = try #require(keypad.key("1"))
        let second = try #require(keypad.key("2"))
        try #require(window.makeFirstResponder(keypad))

        // Act
        keypad.insertTab(nil)
        let afterTab = window.firstResponder
        keypad.insertTab(nil)
        let afterSecondTab = window.firstResponder
        let routed = window.firstResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)

        // Assert
        #expect(afterTab === first && afterSecondTab === second)
        #expect(second.focusRingType == .exterior)
        #expect(routed == true && cancellations == 1 && tones == 0)
    }

}
