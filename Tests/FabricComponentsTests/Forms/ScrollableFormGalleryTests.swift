import AppKit
import FabricComponents
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// Renders a fixed-height room creation sheet and the short and full invitation body.
@MainActor
@Suite(.scratchDirectory)
struct ScrollableFormGalleryTests {
    /// Moving among different body sizes leaves the title and trailing action in place.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func roomCreationKeepsItsTitleAndAction(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let frame = CGSize(width: 520, height: AppKitFormViewport.steppedSheetHeight)
        let steps = [3, 9, 1].enumerated().map { offset, rows in
            Self.sheet(rows: rows, parentHeight: 480, step: offset + 1, stableHeight: frame.height)
        }

        // Act
        let positions = try steps.enumerated().map { offset, step in
            _ = try Self.picture(step.surface, size: frame, appearance: appearance, name: "step-\(offset + 1)")
            return (
                title: step.title.convert(step.title.bounds, to: step.surface).minY,
                action: step.action.convert(step.action.bounds, to: step.surface).maxY,
                body: step.viewport.bounds.height
            )
        }

        // Assert
        let first = try #require(positions.first)
        #expect(first.title == 24)
        #expect(first.action == frame.height - 24)
        #expect(positions.allSatisfy { $0.title == first.title && $0.action == first.action })
        #expect(positions.allSatisfy { $0.body > 0 })
    }

    /// A long Add People editor scrolls to its final recipient with Add still visible above the parent window's edge.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func invitationEditorScrollsWithItsActionsPinned(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let form = Self.sheet(rows: 14, parentHeight: 480, step: nil, stableHeight: nil)
        let size = CGSize(width: 520, height: form.surface.fittingSize.height)

        // Act
        _ = try Self.picture(form.surface, size: size, appearance: appearance, name: "invitation")
        let last = try #require(form.viewport.rows.last)
        _ = last.scrollToVisible(last.bounds)

        // Assert
        #expect(size.height <= 384)
        #expect(form.viewport.contentView.bounds.minY > 0)
        #expect(form.viewport.contentView.bounds.contains(last.convert(last.bounds, to: form.viewport.contentView)))
        #expect(form.action.convert(form.action.bounds, to: form.surface).maxY == size.height - 24)
    }

    /// The directory's focus outline is decorative and stays inside its measured row.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func directoryOutlineLeavesTheRowHitTargetAlone(appearance: ComponentGalleryAppearance, focused: Bool) throws {
        // Arrange
        let row = AppKitFormSurface(radius: 6) { _ in (.windowBackgroundColor, nil, nil) }
        let ring = FormFocusOutlineView(radius: 6) { _ in .keyboardFocusIndicatorColor }
        row.addSubview(ring)
        let size = CGSize(width: 260, height: 48)
        ring.frame = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)

        // Act
        ring.isHidden = !focused
        _ = try Self.picture(row, size: size, appearance: appearance, name: "focus-\(focused)")

        // Assert
        #expect(ring.hitTest(CGPoint(x: 12, y: 12)) == nil)
        #expect(!ring.isAccessibilityElement())
        #expect(ring.layer?.borderWidth == 2)
        #expect(ring.isHidden == !focused)
    }

    /// A directory refusal stays on its own row, with readable, noninteractive history beneath the preview.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func directoryRefusalAndReadonlyPreviewKeepReadableInk(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let surface = AppKitFormSurface(radius: 0) { _ in (.windowBackgroundColor, nil, nil) }
        let row = AppKitFormSurface(radius: 6) { _ in (.controlBackgroundColor, .separatorColor, nil) }
        let portrait = AppKitFormSurface(radius: 8) { _ in (.systemTeal, nil, nil) }
        let line = NSStackView()
        let mark = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSImage())
        let caption = NSTextField(labelWithString: "The server refused the request.")
        caption.font = .systemFont(ofSize: DirectoryRoomRowLayout.captionSize)
        FormFeedbackStyle.refusal.install(in: line, mark: mark, words: caption, action: nil)
        let title = NSTextField(labelWithString: "Project notes")
        let text = AppKitFormLayout.column([title, NSTextField(labelWithString: "12 members"), line], spacing: 3)
        let action = NSTextField(labelWithString: "Join")
        action.translatesAutoresizingMaskIntoConstraints = false
        DirectoryRoomRowLayout.install(in: row, portrait: portrait, text: text, actions: action, hasCaption: true)
        let preview = RoomPreviewMessageList(
            [.init(sender: "member", body: "The room has a new set of notes.", spoken: "member says the room has a new set of notes")],
            title: "Recent messages", senderFont: .boldSystemFont(ofSize: 13), bodyFont: .systemFont(ofSize: 15)
        ) { _ in (.labelColor, .labelColor) }
        let column = AppKitFormLayout.column([row, preview], spacing: 16)
        surface.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            column.topAnchor.constraint(equalTo: surface.topAnchor, constant: 16),
            row.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])

        // Act
        _ = try Self.picture(surface, size: CGSize(width: 440, height: 156), appearance: appearance, name: "directory-preview")
        let message = try #require(preview.arrangedSubviews.first as? NSTextField)

        // Assert
        #expect(row.bounds.height == 82)
        #expect(line.isDescendant(of: row))
        #expect(!message.isSelectable && message.alphaValue == 1)
        #expect(message.cell?.accessibilityLabel() == "member says the room has a new set of notes")
    }

    /// Produces a C67 sheet using the component's stable or content-fitted sizing.
    private static func sheet(rows: Int, parentHeight: CGFloat, step: Int?, stableHeight: CGFloat?) -> (
        surface: AppKitFormSurface, title: NSTextField, action: ContentButtonView, viewport: AppKitFormViewport
    ) {
        let surface = AppKitFormSurface(radius: 0) { _ in (.windowBackgroundColor, nil, nil) }
        let title = NSTextField(labelWithString: step == nil ? "Add People" : "New Group or Room")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = .boldSystemFont(ofSize: 22)
        let close = ContentButtonView(.icon(NSImage(systemSymbolName: "xmark", accessibilityDescription: nil), "Close"),
                                      metrics: ContentButtonMetrics(height: 28, radius: 6, padding: 0, outlineWidth: 0)) { _, _, _ in
            ContentButtonColours(fill: nil, ink: .secondaryLabelColor)
        }
        let action = ContentButtonView(.title(step == nil ? "Add" : step == 3 ? "Create" : "Next", .boldSystemFont(ofSize: 15)),
                                       metrics: ContentButtonMetrics(height: 36, radius: 6, padding: 12, outlineWidth: 0, fixedWidth: 80)) { _, _, _ in
            ContentButtonColours(fill: .systemGreen, ink: .white)
        }
        action.translatesAutoresizingMaskIntoConstraints = false
        let viewport = AppKitFormViewport(spacing: 8, sizing: stableHeight == nil ? .fitParent : .fillSheet, contents: .fields)
        AppKitFormLayout.installSheet(
            in: surface, width: 520, inset: 24, title: title, subtitle: nil, close: close,
            body: AppKitFormLayout.column([viewport], spacing: 0), titleGap: 24, notice: nil,
            leading: nil, actions: [action], height: stableHeight
        )
        viewport.sheetChromeHeight = stableHeight == nil ? surface.fittingSize.height : 0
        let fields = (0..<rows).map { index in
            let field = NSTextField(labelWithString: step == nil ? "@recipient\(index + 1):example.org" : "Room setting \(index + 1)")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(equalToConstant: 32).isActive = true
            return field
        }
        viewport.show(fields, parentHeight: parentHeight)
        return (surface, title, action, viewport)
    }

    /// Saves the just-laid-out component for an offscreen review.
    private static func picture(_ view: NSView, size: CGSize, appearance: ComponentGalleryAppearance, name: String) throws -> NSBitmapImageRep {
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let path = try TestScratch.folder().appending(path: "fabric-forms-2-scroll-\(name)-\(appearance).png")
        try png.write(to: path)
        return bitmap
    }
}
