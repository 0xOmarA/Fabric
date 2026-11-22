import AppKit
import FabricComponents
import Testing

/// Geometry, selection and accessibility of the compact list rows.
@MainActor
struct CompactListRowGalleryTests {
    /// Distinct placements exercise both fixed and flowing trailing text.
    nonisolated static let variants: [CompactListRowVariant] = [.poll, .reaction(scroller: 16), .receipt(scroller: 16), .recipient, .completion, .sharedConversation]

    /// The title gives up space to a trailing timestamp without overlapping its picture or leaving the scroller gutter.
    @Test(arguments: CompactListRowGalleryTests.variants)
    func longLabelsRespectTheCurrentRowsTrailingSpace(variant: CompactListRowVariant) {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 144, height: variant.height)

        // Act
        let left = variant.frames(in: bounds, role: .entry, hasLeading: true, titleWidth: 500, detailWidth: 86, rtl: false)
        let right = variant.frames(in: bounds, role: .entry, hasLeading: true, titleWidth: 500, detailWidth: 86, rtl: true)

        // Assert
        if case .receipt = variant {
            #expect(left.leading.width == 28 && left.leading.height == 28)
            #expect(left.leading.maxX + 10 == left.title.minX)
        } else {
            #expect(left.leading.width == 20 && left.leading.height == 20)
            #expect(left.leading.maxX + 8 == left.title.minX)
        }
        #expect(left.detail.isEmpty || left.title.maxX <= left.detail.minX)
        #expect(left.detail.isEmpty || left.detail.maxX <= (variant == .recipient ? 136 : 132))
        if case .reaction = variant {
            #expect(left.detail.maxX <= 114)
        }
        #expect(right.leading.maxX + left.leading.minX == bounds.width)
        #expect(right.title.maxX + left.title.minX == bounds.width)
    }

    /// The pointer's face is visible both over a keyboard selection and on an otherwise idle recipient.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func holdingARecipientPreservesTheKeyboardSelection(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let row = CompactListRowView(variant: .recipient)
        let size = CGSize(width: 144, height: CompactListRowVariant.recipient.height)
        let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let shade = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.25)

        // Act
        row.pressedFill = shade
        let pressed = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        row.selection = blue
        let heldSelection = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        row.pressedFill = nil
        let released = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let face = try #require(pressed.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        let mixed = try #require(heldSelection.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        let selection = try #require(released.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))

        // Assert
        #expect(size.height == 32)
        #expect(abs(face.alphaComponent - 0.25) < 0.02 && face.redComponent > 0.9)
        #expect(mixed.redComponent > 0.15 && mixed.blueComponent > 0.5)
        #expect(selection.redComponent < 0.02 && selection.blueComponent > 0.9)
    }

    /// A passive label is spoken once. An option keeps text decoration separate from its own action.
    @Test(arguments: CompactListRowGalleryTests.variants, ComponentGalleryAppearance.allCases)
    func passiveAndChosenRowsShowTheirTextWithoutSharingAnAction(
        variant: CompactListRowVariant, appearance: ComponentGalleryAppearance
    ) throws {
        // Arrange
        let isChoice = variant == .recipient || variant == .completion
        let spoken = isChoice ? nil : "A bird, 09:00"
        let row = CompactListRowView(variant: variant, spoken: spoken)
        let selection = NSColor(srgbRed: 0.16, green: 0.35, blue: 0.75, alpha: 1)
        let font = NSFont.systemFont(ofSize: 13)
        let size = CGSize(width: 144, height: variant.height)
        row.title.stringValue = "A bird"
        row.title.font = font
        row.detail.stringValue = "09:00"
        row.detail.font = font

        // Act
        let plainBitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let plain = try #require(plainBitmap.cgImage)
        let plainBytes = try #require(plain.dataProvider?.data as Data?)
        row.selection = isChoice ? selection : nil
        let currentBitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let current = try #require(currentBitmap.cgImage)
        let currentBytes = try #require(current.dataProvider?.data as Data?)

        // Assert
        #expect(plainBytes[plain.bytesPerRow + 3] == 0)
        #expect(currentBytes[current.bytesPerRow + 3] == (isChoice ? 255 : 0))
        #expect(row.isAccessibilityElement() == !isChoice)
        #expect(row.accessibilityLabel() == spoken)
        if !isChoice {
            #expect(row.accessibilityRole() == .staticText)
        }
        #expect(!row.title.isAccessibilityElement())
        #expect(!row.detail.isAccessibilityElement())
    }

    /// A compact recipient shows the complete name and disambiguating address when both fit.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func shortRecipientNamesAndAddressesKeepTheirFullDrawableWidth(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 496, height: 96)
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        let people: [(String, String?)] = [("River Tern", nil), ("Gull Reed", "@gull:example.org"), ("Gull Reed", "@gull2:example.org")]
        let rows = people.enumerated().map { index, person in
            let row = Self.recipient(name: person.0, address: person.1)
            row.frame = CGRect(x: 0, y: CGFloat(index) * 32, width: size.width, height: 32)
            view.addSubview(row)
            return row
        }
        if let selected = rows.first {
            selected.selection = .systemIndigo
            selected.title.textColor = .white
        }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try RowsGalleryArtifact.write(bitmap, named: "recipient-suggestions", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsWide >= 496)
        // A46: the row's 8 pt padding, the 20 pt picture and the 8 pt gap put the name 36 pt into the row.
        #expect(rows.allSatisfy { $0.subviews.first?.frame.minX == 8 && $0.title.frame.minX == 36 })
        for row in rows {
            #expect(row.title.font?.pointSize == 14 && row.detail.font?.pointSize == 13)
            #expect(row.title.frame.width >= Self.drawableWidth(of: row.title))
            if !row.detail.isHidden {
                #expect(row.detail.frame.minX == row.title.frame.maxX + 6)
                #expect(row.detail.frame.width >= Self.drawableWidth(of: row.detail))
            }
        }
    }

    /// An overlong display name gives up room to a duplicate's address when the two cannot fit.
    @Test func longRecipientKeepsAVisibleShareForTheAddress() {
        // Arrange
        let row = Self.recipient(name: String(repeating: "River ", count: 24), address: "@river-two:example.org")
        row.frame = CGRect(x: 0, y: 0, width: 320, height: 32)

        // Act
        row.layoutSubtreeIfNeeded()

        // Assert
        #expect(row.title.frame.width < Self.drawableWidth(of: row.title))
        #expect(row.detail.frame.width >= 75)
        #expect(row.detail.frame.minX == row.title.frame.maxX + 6)
        #expect(row.detail.frame.maxX == row.bounds.maxX - 8)
    }

    /// A reader's same-day time keeps its whole value, "AM" included, in the 440 pt Seen By sheet: the row measures
    /// the time in its final font before it gives the name the rest (C-379).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aReceiptTimeKeepsItsWholeValue(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 440, height: CompactListRowVariant.receipt(scroller: 16).height * 2)
        let dark = appearance == .dark || appearance == .increasedDark
        let view = ActivityCardField(fill: dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1))
        view.frame = CGRect(origin: .zero, size: size)
        let readers = [("Heron Fieldwork Notes Example Reader", "At 9:01 AM"), ("Tern", "By 11:58 PM")]
        let rows = readers.enumerated().map { index, reader in
            let row = CompactListRowView(variant: .receipt(scroller: 16), leading: NSView())
            row.title.stringValue = reader.0
            row.title.font = .systemFont(ofSize: 15, weight: .bold)
            row.detail.stringValue = reader.1
            row.detail.font = .systemFont(ofSize: 12)
            row.frame = CGRect(x: 0, y: CGFloat(index) * size.height / 2, width: size.width, height: size.height / 2)
            view.addSubview(row)
            return row
        }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try RowsGalleryArtifact.write(bitmap, named: "receipt-times", appearance: appearance)

        // Assert
        for row in rows {
            #expect(row.detail.frame.width >= Self.drawableWidth(of: row.detail))
            #expect(row.title.frame.maxX + 12 <= row.detail.frame.minX + 0.5)
        }
    }

    /// The Add People caller supplies its family and sizes before the compact row applies the recipient role.
    private static func recipient(name: String, address: String?) -> CompactListRowView {
        let row = CompactListRowView(variant: .recipient, leading: NSView())
        row.title.stringValue = name
        row.title.font = .systemFont(ofSize: 15, weight: .bold)
        row.detail.stringValue = address ?? ""
        row.detail.font = .systemFont(ofSize: 13)
        row.detail.isHidden = address == nil
        return row
    }

    /// Independent string measurement with the label's drawn font and one inset on either side.
    private static func drawableWidth(of label: NSTextField) -> CGFloat {
        ceil(label.stringValue.size(withAttributes: [.font: label.font ?? NSFont.systemFont(ofSize: 13)]).width) + 4
    }
}
