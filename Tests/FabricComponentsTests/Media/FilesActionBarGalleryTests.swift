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
        let buttons = commands.map { command in
            let button = ActionButtonView()
            button.image = NSImage(systemSymbolName: command.1, accessibilityDescription: command.0)
            button.isBordered = false
            button.contentTintColor = .labelColor
            button.setAccessibilityLabel(command.0)
            return button
        }
        bar.showControls(buttons)
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 168, height: 72))
        host.wantsLayer = true
        let dark = appearance == .dark || appearance == .increasedDark
        host.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : .white).cgColor
        bar.frame = CGRect(x: (host.bounds.width - bar.width) / 2, y: 16, width: bar.width, height: FilesActionBar.height)
        host.addSubview(bar)

        let first = try #require(buttons.first)
        first.wantsLayer = true
        let face = InteractionTreatmentLayer()
        first.layer?.insertSublayer(face, at: 0)
        let states = [
            ("rest", InteractionState()),
            ("hovered", InteractionState(isHovered: true)),
            ("pressed", InteractionState(isHovered: true, isPressed: true)),
            ("disabled", InteractionState(isEnabled: false)),
        ]

        // Act
        var plateSizes: [CGSize] = []
        for (name, state) in states {
            host.layoutSubtreeIfNeeded()
            first.isEnabled = state.isEnabled
            let hover = (dark ? NSColor.white : .black).withAlphaComponent(0.12)
            FileActionTreatment.show(face, in: first.bounds, state: state, hover: hover)
            let bitmap = try #require(ComponentGallery.bitmap(size: host.bounds.size, appearance: appearance) { _ in host })
            if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let file = "files-actions-\(commands.count)-\(name)-\(appearance.appearance.rawValue).png"
                try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
            }
            plateSizes.append(face.frame.size)
        }

        // Assert
        #expect(bar.frame.size == CGSize(width: offersForward ? 136 : 104, height: 40))
        #expect(plateSizes.allSatisfy { $0 == CGSize(width: 28, height: 28) })
        #expect(buttons.allSatisfy { $0.frame.size == CGSize(width: 32, height: 32) })
        #expect((bar.accessibilityChildren() as? [NSButton]) == buttons)
        #expect(buttons.map { $0.accessibilityLabel() } == commands.map(\.0))
    }
}
