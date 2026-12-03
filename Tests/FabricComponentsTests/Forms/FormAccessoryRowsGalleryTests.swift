import AppKit
import FabricComponents
import Foundation
import SwiftUI
import Testing

/// The form's warning, compact popover, exception row and Settings frame use their measured native layouts.
@MainActor
struct FormAccessoryRowsGalleryTests {
    /// A reason with no fix keeps the whole measure. A fix leaves the checkbox below its own sentence.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func warningFixStaysWithItsReason(appearance: ComponentGalleryAppearance, offersFix: Bool) throws {
        // Arrange
        _ = NSApplication.shared
        let row = NSView()
        let mark = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        mark.contentTintColor = .systemOrange
        let sentence = NSTextField(wrappingLabelWithString: "Keep Fabric open while notifications are finishing.")
        let checkbox = NSButton(checkboxWithTitle: "Don't ask again", target: nil, action: nil)
        let fix = NSButton(title: "Show Details", target: nil, action: nil)
        for view in [mark, sentence, checkbox, fix] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        AppKitFormAccessoryRows.installReason(in: row, width: 432, glyph: mark, sentence: sentence, checkbox: checkbox,
                                             fix: offersFix ? fix : nil)
        let panel = NSView()
        panel.addSubview(row)
        FormGalleryBackdrop.show(behind: panel, appearance: appearance)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
            row.topAnchor.constraint(equalTo: panel.topAnchor, constant: 16),
        ])

        // Act
        let size = CGSize(width: 464, height: row.fittingSize.height + 32)
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in panel })
        try FrameGalleryPicture.write(picture, named: "quit-reason-\(appearance)-\(offersFix)")

        // Assert
        let text = sentence.alignmentRect(forFrame: sentence.frame)
        let option = checkbox.alignmentRect(forFrame: checkbox.frame)
        #expect(text.minX == 22)
        #expect(option.minX == text.minX && option.maxY + 6 == text.minY)
        #expect(row.subviews.contains { $0 === fix } == offersFix)
        if offersFix {
            let action = fix.alignmentRect(forFrame: fix.frame)
            #expect(action.maxX == 432 && text.maxX + 12 <= action.minX)
        }
    }

    /// Empty and filled requests keep Return's target below the field in the same compact card.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func requestActionKeepsItsInset(appearance: ComponentGalleryAppearance, hasText: Bool) throws {
        // Arrange
        _ = NSApplication.shared
        let root = NSView()
        FormGalleryBackdrop.show(behind: root, appearance: appearance)
        let field = NSTextField(string: hasText ? "I'd like to join the weekend group." : "")
        field.placeholderString = "Add a message (optional)"
        let send = NSButton(title: "Send Request", target: nil, action: nil)
        send.keyEquivalent = "\r"
        for view in [field, send] { view.translatesAutoresizingMaskIntoConstraints = false }
        field.heightAnchor.constraint(equalToConstant: 68).isActive = true
        send.heightAnchor.constraint(equalToConstant: 36).isActive = true
        AppKitFormAccessoryRows.installRequest(in: root, field: field, action: send)

        // Act
        let picture = try #require(ComponentGallery.bitmap(size: root.fittingSize, appearance: appearance) { _ in root })
        try FrameGalleryPicture.write(picture, named: "request-card-\(appearance)-\(hasText)")

        // Assert
        #expect(root.frame.width == 300 && field.frame.width == 268)
        #expect(field.frame.maxX == send.frame.maxX && send.frame.maxX == 284)
        #expect(send.frame.minY == 16 && field.frame.minY - send.frame.maxY == 12)
        #expect(send.keyEquivalent == "\r")
    }

    /// The same row fits long and short names while respecting the control's intrinsic size.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func exceptionNamesKeepTheirControlWhenTheyWrap(appearance: ComponentGalleryAppearance, long: Bool) throws {
        // Arrange
        _ = NSApplication.shared
        let name = long ? "Planning and support conversations for the community workspace" : "Planning"
        let font = NSFont.systemFont(ofSize: 13)
        let selection = MenuPickerView(glyph: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil), font: font) { _, _ in
            [.font: font, .foregroundColor: NSColor.labelColor]
        } colours: { _, _ in
            SelectColours(fill: .windowBackgroundColor, edge: .separatorColor, ink: .labelColor)
        }
        selection.addItems(withTitles: ["All Messages", "Mentions and Keywords", "Mute", "Use Account Default"])
        selection.selectItem(at: 1)
        let root = NSHostingView(rootView: FormLabelAccessoryRow(symbol: NSImage(systemSymbolName: "number", accessibilityDescription: nil),
                                                                 ink: .secondary) {
            Text(name)
        } accessory: {
            RecordControl(control: selection)
        }
        .frame(width: 460)
        .padding(10)
        .background(Color(nsColor: .windowBackgroundColor)))

        // Act
        let size = root.fittingSize
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try FrameGalleryPicture.write(picture, named: "notification-exception-\(appearance)-\(long)")

        // Assert
        #expect(selection.isDescendant(of: root))
        let face = selection.alignmentRect(forFrame: selection.bounds)
        let menu = root.convert(face, from: selection)
        #expect(menu.width == 240 && menu.height == 36)
        #expect(size.width == 480 && menu.maxX <= size.width)
        if long {
            #expect(menu.minX == 10 && size.height >= 88)
        } else {
            #expect(menu.minX > 210 && size.height == 56)
        }
    }

    /// The window frame and the pinned header agree at both heights without exposing native titlebar buttons.
    @Test(arguments: ComponentGalleryAppearance.allCases, [480, 640])
    func settingsFrameKeepsItsHeader(appearance: ComponentGalleryAppearance, height: Int) throws {
        // Arrange
        _ = NSApplication.shared
        let window = NSWindow(contentRect: SettingsWindowLayout.initialFrame, styleMask: [.titled], backing: .buffered, defer: true)
        let autosave = "SettingsGallery-\(UUID())"
        defer {
            window.close()
            NSWindow.removeFrame(usingName: autosave)
        }
        let header = NSHostingView(rootView: FormTitleBar(style: .settings, surface: Color(nsColor: .windowBackgroundColor), separator: Color(nsColor: .separatorColor)) {
            Text("Notifications").font(.system(size: 22, weight: .bold))
        } close: {
            Button(action: {}) { Image(systemName: "xmark") }.buttonStyle(.borderless).frame(width: 28, height: 28)
        })
        let content = NSHostingView(rootView: Text("What to notify you about").font(.system(size: 15, weight: .semibold))
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        let root = NSView()
        FormGalleryBackdrop.show(behind: root, appearance: appearance)
        SettingsWindowLayout.configure(window, autosaveName: autosave)
        SettingsWindowLayout.installTitle(header, above: content, in: root)
        let size = CGSize(width: 780, height: height)

        // Act
        window.setContentSize(size)
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try FrameGalleryPicture.write(picture, named: "settings-frame-\(appearance)-\(height)")

        // Assert
        #expect(window.contentMinSize == CGSize(width: 780, height: 480))
        #expect(window.contentMaxSize.width == 780)
        #expect(header.frame.height == 77 && header.frame.maxY == root.bounds.maxY)
        #expect(content.frame.maxY == header.frame.minY)
        #expect(window.titleVisibility == .hidden && window.titlebarAppearsTransparent)
    }

    /// Hosts an existing native choice control for the size assertions.
    private struct RecordControl: NSViewRepresentable {
        /// The mounted control.
        let control: MenuPickerView

        /// Keeps the supplied choice.
        func makeNSView(context: Context) -> MenuPickerView { control }

        /// No changes for a static gallery.
        func updateNSView(_ view: MenuPickerView, context: Context) {}

        /// Uses the standard Settings picker measure and visible height.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: MenuPickerView, context: Context) -> CGSize? {
            CGSize(width: 240, height: SelectMetrics.height)
        }
    }
}
