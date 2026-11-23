import AppKit
import FabricComponents
import Testing

/// Native file actions explain why their original is temporarily unavailable.
@MainActor
struct OriginalFileActionGalleryTests {
    /// The menu and card use the same availability and explanation for the same original.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func nativeActionsExplainWhenTheOriginalIsPending(_ pending: Bool, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let message = "Available when the download finishes"
        let state = OriginalFileActionState(pendingReason: pending ? message : nil)
        let commands = [("Save…", "square.and.arrow.down"), ("Forward", "arrowshape.turn.up.right"),
                        ("Show in Conversation", "info.circle"), ("More", "ellipsis")]
        let controls = commands.map { title, symbol in
            let button = ActionButtonView()
            button.title = title
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.contentTintColor = .labelColor
            return button
        }
        let button = try #require(controls.first)
        let bar = FilesActionBar(label: "File actions") { _ in .separatorColor }
        bar.showControls(controls)
        let menu = ["Save…", "Copy Image", "Share"].map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") }
        let size = CGSize(width: 168, height: 72)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        host.wantsLayer = true
        let dark = appearance == .dark || appearance == .increasedDark
        host.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : .white).cgColor
        bar.frame = CGRect(x: 16, y: 16, width: bar.width, height: FilesActionBar.height)
        host.addSubview(bar)

        // Act
        state.apply(to: button, title: button.title)
        menu.forEach { state.apply(to: $0) }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let name = "file-action-\(pending ? "pending" : "ready")-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: name))
        }

        // Assert
        #expect(button.isEnabled == !pending)
        #expect(button.toolTip == (pending ? message : "Save…"))
        #expect((button.accessibilityHelp() == message) == pending)
        #expect(menu.allSatisfy { $0.isEnabled == !pending && $0.subtitle == (pending ? message : nil) })
    }
}
