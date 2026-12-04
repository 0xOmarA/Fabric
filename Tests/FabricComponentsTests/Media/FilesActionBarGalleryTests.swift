import AppKit
import FabricComponents
import Testing

/// Draws the Files action bar with the same ordered controls in each appearance.
@MainActor
struct FilesActionBarGalleryTests {
    /// Three or four actions fit the measured glass and remain in the same order.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func fileActionsFitTheGlassBar(_ offersForward: Bool, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let commands = [("Save", "square.and.arrow.down")]
            + (offersForward ? [("Forward", "arrowshape.turn.up.right")] : [])
            + [("Show in Conversation", "text.bubble"), ("More", "ellipsis")]
        let bar = FilesActionBar(label: "File actions") { _ in .separatorColor }
        let colours = IconButtonColours(ink: .labelColor, hover: NSColor.labelColor.withAlphaComponent(0.12))
        let buttons = commands.map { command in
            IconButtonView(
                image: NSImage(systemSymbolName: command.1, accessibilityDescription: command.0), label: command.0, shape: .messageAction,
                colours: colours)
        }
        bar.showControls(buttons)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 168, height: 72))
        host.wantsLayer = true
        let dark = appearance == .dark || appearance == .increasedDark
        host.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : .white).cgColor
        bar.frame = CGRect(x: (host.bounds.width - bar.width) / 2, y: 16, width: bar.width, height: FilesActionBar.height)
        host.addSubview(bar)

        let first = try #require(buttons.first)
        let states = [
            ("rest", false, false, true),
            ("hovered", true, false, true),
            ("pressed", true, true, true),
            ("disabled", false, false, false),
        ]

        // Act
        var plateSizes: [CGSize] = []
        for (name, hovered, pressed, enabled) in states {
            host.layoutSubtreeIfNeeded()
            first.isEnabled = enabled
            first.setHovered(hovered, animated: false)
            first.isHighlighted = pressed
            let bitmap = try #require(ComponentGallery.bitmap(size: host.bounds.size, appearance: appearance) { _ in host })
            if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let file = "files-actions-\(commands.count)-\(name)-\(appearance.appearance.rawValue).png"
                try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
            }
            plateSizes.append(try #require(first.layer).bounds.size)
        }

        // Assert
        #expect(bar.frame.size == CGSize(width: offersForward ? 136 : 104, height: 40))
        #expect(plateSizes.allSatisfy { $0 == CGSize(width: 32, height: 32) })
        #expect(buttons.allSatisfy { $0.frame.size == CGSize(width: 32, height: 32) })
        #expect((bar.accessibilityChildren() as? [NSButton]) == buttons)
        #expect(buttons.map { $0.accessibilityLabel() } == commands.map(\.0))
    }
}
