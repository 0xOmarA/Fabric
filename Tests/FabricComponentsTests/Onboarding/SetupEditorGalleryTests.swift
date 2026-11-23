import AppKit
import FabricComponents
import Testing

/// Native setup editor geometry and focus treatment at both setup widths without entering a field editor.
@MainActor
struct SetupEditorGalleryTests {
    /// A keyboard focus or refusal adds the measured exterior halo and never shifts the native field.
    @Test(arguments: ComponentGalleryAppearance.allCases, [SetupEditorLook.rest, .focused, .refused])
    func fieldKeepsItsLineAndMeasuredEdge(_ appearance: ComponentGalleryAppearance, look: SetupEditorLook) throws {
        // Arrange
        let field = NSTextField(string: "mo")
        let box = SetupFieldBoxView(
            field: field, chrome: chrome(), fallbackFont: .systemFont(ofSize: 18),
            suffixContents: NSAttributedString.init(string:), labelForSuffix: { Suffix($0) }, colours: palette)
        box.editorLook = look
        box.suffix = ":a-very-long-homeserver.example.org"

        // Act
        let size = CGSize(width: 328, height: 54)
        let image = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in box }
        let suffix = try #require(box.editorSuffixLabel)

        // Assert
        #expect(image != nil)
        #expect(box.controlRect == CGRect(x: 4, y: 4, width: 320, height: 46))
        #expect(box.faceRadius == 12)
        #expect(field.frame.minX == 16)
        #expect(suffix.frame.width <= 148)
        #expect(box.focusHaloColour == palette(look, box.effectiveAppearance).halo?.cgColor)
        #expect(box.borderColour == palette(look, box.effectiveAppearance).edge.cgColor)
    }

    /// A secure step uses its smaller corner and leaves the supplied native secure control unmounted.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func secureStepKeepsTheNativeEditorAndItsStepCorner(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let field = NSSecureTextField(frame: .zero)
        field.placeholderString = "Recovery key"
        let box = SetupFieldBoxView(
            field: field, chrome: chrome(), fallbackFont: .systemFont(ofSize: 18),
            suffixContents: NSAttributedString.init(string:), labelForSuffix: { Suffix($0) }, colours: palette)
        box.cornerRadius = SetupEditorMetrics.stepRadius

        // Act
        let rendered = ComponentGallery.bitmap(size: CGSize(width: 668, height: 54), appearance: appearance) { _ in box }

        // Assert
        #expect(rendered != nil)
        #expect(box.textField === field && box.editorSuffixLabel == nil)
        #expect(box.faceRadius == 8 && box.controlRect.height == 46)
        #expect(field.currentEditor() == nil)
    }

    /// The pop-up keeps its selected region and title geometry while disabled or focused.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func selectKeepsTheChevronAndNativeSelection(_ appearance: ComponentGalleryAppearance, enabled: Bool) {
        // Arrange
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.addItems(withTitles: ["Canada", "Japan"])
        menu.selectItem(withTitle: "Japan")
        menu.isEnabled = enabled
        let image = NSImage(size: CGSize(width: 12, height: 8))
        let box = SetupSelectBoxView(popUp: menu, chrome: chrome(), image: image, imageTint: .labelColor, colours: palette)
        box.editorLook = enabled ? .focused : .rest

        // Act
        let pixels = ComponentGallery.bitmap(size: CGSize(width: 408, height: 54), appearance: appearance) { _ in box }

        // Assert
        #expect(pixels != nil)
        #expect(box.regionMenu === menu && menu.titleOfSelectedItem == "Japan")
        #expect(box.controlFrame == CGRect(x: 4, y: 4, width: 400, height: 46))
        #expect(box.chevronImageView.frame.maxX == 395 && box.chevronImageView.frame.midY == 27)
        #expect(box.chevronImageView.alphaValue == (enabled ? 1 : 0.45))
        #expect(box.borderColour == palette(box.editorLook, box.effectiveAppearance).edge.cgColor)
    }

    /// Supplies an appearance-independent palette for geometry and a distinct ink for each edge state.
    private func palette(_ look: SetupEditorLook, _ appearance: NSAppearance) -> SetupEditorPalette {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill: NSColor = dark ? .black : .white
        let edge: NSColor = switch look {
        case .rest: .gray
        case .focused: .blue
        case .refused: .red
        }
        let halo: NSColor? = switch look {
        case .rest: nil
        case .focused: edge.withAlphaComponent(0.3)
        case .refused: edge.withAlphaComponent(0.52)
        }
        return SetupEditorPalette(fill: fill, edge: edge, halo: halo)
    }

    /// The application uses its continuous inside edge through the same measured slots.
    private func chrome() -> SetupEditorChrome {
        let edge = CAShapeLayer()
        return SetupEditorChrome(edge: edge) { rect, radius, width, colour in
            edge.frame = rect
            let inside = edge.bounds.insetBy(dx: width / 2, dy: width / 2)
            edge.path = NSBezierPath(roundedRect: inside, xRadius: radius, yRadius: radius).cgPath
            edge.fillColor = nil
            edge.strokeColor = colour
            edge.lineWidth = width
        }
    }

    /// A passive suffix with a deliberately large natural width.
    private final class Suffix: NSTextField, SetupEditorSuffix {
        /// The measured first-ink point in this gallery label.
        var textInset: CGFloat { 3 }
        /// The natural width that would otherwise squeeze the native field.
        var fittingWidth: CGFloat { 220 }

        /// Creates the label from the caller's display words.
        init(_ text: NSAttributedString) {
            super.init(frame: .zero)
            attributedStringValue = text
            isEditable = false
            isSelectable = false
            isBordered = false
            drawsBackground = false
        }

        /// Labels are created only with their gallery text.
        required init?(coder: NSCoder) { nil }
    }
}
