import AppKit
import FabricComponents
import Testing

/// The recovery key card keeps its measure and grouped presentation in every appearance.
@MainActor
struct RecoveryKeyGalleryTests {
    /// The twelve groups draw on three lines, with the measured inset, text size and outline.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func showsFourGroupsPerLineWithAVisibleEdge(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let fixture = "abcd efgh jkmn pqrs tuvw xyza bcde fghj kmnp qrst uvwx yzab"
        let card = RecoveryKeyCardView(key: fixture, description: "Recovery key") { native in
            let dark = native.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return (.labelColor, NSColor(white: dark ? 0.17 : 0.95, alpha: 1), .separatorColor)
        }
        let width: CGFloat = 360

        // Act
        let height = card.fittedHeight(forWidth: width)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: height), appearance: appearance) { _ in card })
        try GalleryOutput.signIn.save(bitmap, as: "recovery-key-\(appearance)")
        let lines = card.label.stringValue.split(separator: "\n").map { $0.split(separator: " ").count }
        let titleFont = card.label.attributedStringValue.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont
        let edge = try #require(card.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)

        // Assert
        #expect(lines == [4, 4, 4])
        #expect(card.label.frame.insetBy(dx: -16, dy: -16) == card.bounds)
        #expect(card.label.accessibilityLabel() == "Recovery key")
        #expect(titleFont?.pointSize == 16)
        #expect(card.layer?.cornerRadius == 12)
        #expect(edge.strokeColor != nil && edge.lineWidth == 1)
    }

    /// The synthetic key stays above independent copy and save actions in both placements.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func keepsActionsBelowTheKey(_ appearance: ComponentGalleryAppearance, leading: Bool) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let fixture = "abcd efgh jkmn pqrs tuvw xyza bcde fghj kmnp qrst uvwx yzab"
        let card = RecoveryKeyCardView(key: fixture, description: "Recovery key") { _ in
            (dark ? .white : .black, NSColor(white: dark ? 0.18 : 0.96, alpha: 1), NSColor(white: dark ? 0.34 : 0.79, alpha: 1))
        }
        let copy = NSButton(title: "Copy", target: nil, action: nil)
        let save = NSButton(title: "Save to File…", target: nil, action: nil)
        copy.frame.size = CGSize(width: 70, height: 36)
        save.frame.size = CGSize(width: 120, height: 36)
        let width: CGFloat = 400
        let row = card.row(copy: copy, save: save, width: width, gap: 20, leadingAligned: leading)
        let frame = CGRect(x: 0, y: 0, width: width, height: row.height)
        let column = FlippedContainerView(frame: frame)
        column.wantsLayer = true
        column.layer?.backgroundColor = NSColor(white: dark ? 0.12 : 1, alpha: 1).cgColor
        row.views.forEach(column.addSubview)

        // Act
        row.place(frame)
        let bitmap = try #require(ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in column })
        try GalleryOutput.signIn.save(bitmap, as: "recovery-key-actions-\(leading)-\(appearance)")

        // Assert
        #expect(row.views.first === card && row.views.last === save)
        #expect(copy.frame.minY - card.frame.maxY == 16)
        #expect(save.frame.minY == copy.frame.minY)
        #expect(save.frame.minX - copy.frame.maxX == 20)
        #expect(copy.frame.minX == (leading ? 0 : 95))
    }
}
