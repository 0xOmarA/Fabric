import AppKit
import FabricComponents
import Testing

/// The compact poll's independently scrolling choices in every display appearance.
@MainActor
struct ComposerPollCritiqueGalleryTests {
    /// Twenty measured choices keep a scrollable document inside the available card.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func maximumPollKeepsEveryChoiceAndBoundsTheViewport(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let list = ComposerPollChoiceList()
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 165))
        host.addSubview(list)

        // Act
        let viewport = ComposerPollChoiceList.viewportHeight(target: 16, available: 200, fields: 20)
        let standardViewport = ComposerPollChoiceList.viewportHeight(target: 164.8, available: 400, fields: 20)
        list.place(width: 320, bandHeight: 43 + viewport, fields: 20)
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(bitmap.pixelsHigh == 330)
        #expect(list.frame == CGRect(x: 0, y: 36, width: 320, height: viewport))
        #expect(viewport == ComposerPollChoiceList.contentHeight(fields: 2) + ComposerPollChoiceList.fieldGap + ComposerPollChoiceList.fieldHeight / 2)
        #expect(list.choices.frame.height == 754)
        #expect(standardViewport == 146)
        #expect(list.hasVerticalScroller)
    }

    /// In a short composer (a 760 × 480 window) the choices still show at least two whole fields, and half of a third
    /// where the poll has more, so a person sees that the choices go on; a two-choice poll shows exactly its two (A134).
    @Test func aShortComposerShowsTwoChoicesAndACutThird() {
        // Arrange
        let two = ComposerPollChoiceList.contentHeight(fields: 2)
        let cut = two + ComposerPollChoiceList.fieldGap + ComposerPollChoiceList.fieldHeight / 2

        // Act
        let twoChoices = ComposerPollChoiceList.viewportHeight(target: 16, available: 300, fields: 2)
        let threeChoices = ComposerPollChoiceList.viewportHeight(target: 16, available: 300, fields: 3)
        let twentyChoices = ComposerPollChoiceList.viewportHeight(target: 16, available: 300, fields: 20)
        let noRoom = ComposerPollChoiceList.viewportHeight(target: 16, available: 40, fields: 20)

        // Assert
        #expect(twoChoices == two)
        #expect(threeChoices == cut && twentyChoices == cut)
        #expect(noRoom == 40)
    }

    /// B-100: a new choice fills the reserved space without moving or narrowing the choice being edited.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func addingAPollChoiceKeepsItsNeighboursInPlace(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 320
        let viewport = ComposerPollChoiceList.viewportHeight(target: 164, available: 200)
        let size = CGSize(width: width, height: ComposerPollChoiceList.headerHeight + viewport + ComposerPollChoiceList.footerHeight)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let list = ComposerPollChoiceList()
        host.addSubview(list)
        let fields = (1...4).map { index in
            let choice = ComposerPollChoiceField(fill: .controlBackgroundColor, focusInk: .controlAccentColor)
            choice.font = .systemFont(ofSize: 13)
            choice.placeholderString = "Choice \(index)"
            list.choices.addSubview(choice)
            return choice
        }
        let removes = fields.map { _ in
            let button = NSButton(title: "×", target: nil, action: nil)
            button.isBordered = false
            button.isHidden = true
            list.choices.addSubview(button)
            return button
        }
        fields[0].stringValue = "Tuesday"
        fields[1].stringValue = "Wednesday"
        fields[2].showsFocus = true
        fields[3].isHidden = true

        // Act
        list.place(width: width, bandHeight: size.height, fields: 3)
        list.placeChoices(fields: fields, removeButtons: removes, direction: .leftToRight)
        let active = fields[2].frame
        let before = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        fields[2].stringValue = "Friday"
        fields[3].isHidden = false
        removes[2].isHidden = false
        list.place(width: width, bandHeight: size.height, fields: 4)
        list.placeChoices(fields: fields, removeButtons: removes, direction: .leftToRight)
        let after = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try FrameGalleryPicture.write(before, named: "poll-choice-before-\(appearance)")
        try FrameGalleryPicture.write(after, named: "poll-choice-after-\(appearance)")

        // Assert
        #expect(fields[2].frame == active)
        #expect(fields[3].frame.minY == active.maxY + ComposerPollChoiceList.fieldGap)
        #expect(list.contentView.documentVisibleRect.contains(fields[3].frame))
    }

    /// An empty and a filled poll choice have the same line centre as their Remove target.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pollChoiceCentresTheNativeTextAndPlaceholder(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let choice = ComposerPollChoiceField(fill: .lightGray, focusInk: .controlAccentColor)
        choice.font = .systemFont(ofSize: 13)
        choice.textColor = .black
        choice.placeholderString = "Choice 1"
        let size = CGSize(width: 160, height: 32)

        // Act
        let empty = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })
        let placeholder = choice.lineFrame
        choice.stringValue = "Wednesday"
        let filled = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice })

        let inkRows = (6..<(filled.pixelsHigh - 6)).filter { row in
            (20..<(filled.pixelsWide - 20)).contains { column in
                guard let pixel = filled.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                return pixel.alphaComponent > 0.95 && pixel.redComponent < 0.3 && pixel.greenComponent < 0.3 && pixel.blueComponent < 0.3
            }
        }

        // Assert
        let firstInk = try #require(inkRows.first)
        let lastInk = try #require(inkRows.last)
        #expect(abs((firstInk + lastInk) / 2 - filled.pixelsHigh / 2) <= 6)
        for row in [8, filled.pixelsHigh - 8] {
            let fill = try #require(filled.colorAt(x: filled.pixelsWide - 24, y: row)?.usingColorSpace(.sRGB))
            #expect(fill.alphaComponent > 0.95 && (0.55...0.8).contains(fill.redComponent))
        }
        #expect(empty.pixelsHigh == 64 && filled.pixelsHigh == 64)
        #expect(placeholder == choice.lineFrame)
        #expect(placeholder.minX == 8 && placeholder.maxX == 152)
        #expect(placeholder.midY == 16 && (14...21).contains(placeholder.height))
    }
}
