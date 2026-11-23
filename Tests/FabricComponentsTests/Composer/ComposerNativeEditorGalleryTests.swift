import AppKit
import FabricComponents
import Testing

/// The native field and its marks share the same kit construction in a conversation or an inline edit.
@MainActor
struct ComposerNativeEditorGalleryTests {
    /// TextKit's editor holds its content, width tracking, undo and typing font while the host applies its spelling policy.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func nativeEditorKeepsTextKitInputSettings(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let system = ComposerNativeEditor.textSystem()
        let editor = ComposerNativeEditorView(frame: system.frame, textContainer: system.container)
        let font = NSFont.systemFont(ofSize: 15)
        let size = CGSize(width: 320, height: 60)
        var appliedSpelling = false

        // Act
        ComposerNativeEditor.configure(editor, typingAttributes: [.font: font]) {
            appliedSpelling = true
            editor.isContinuousSpellCheckingEnabled = false
        }
        editor.string = "Native draft"
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in editor })

        // Assert
        #expect(editor.textLayoutManager?.textContentManager === system.storage)
        #expect(system.container.widthTracksTextView && system.container.lineFragmentPadding == 0)
        #expect(appliedSpelling && !editor.isContinuousSpellCheckingEnabled)
        #expect(editor.allowsUndo && editor.isEditable && editor.isSelectable && editor.isRichText)
        #expect(!editor.importsGraphics && !editor.isAutomaticLinkDetectionEnabled)
        #expect(!editor.isAutomaticQuoteSubstitutionEnabled && !editor.isAutomaticDashSubstitutionEnabled)
        #expect(editor.string == "Native draft" && bitmap.pixelsWide == 640)
    }

    /// Decorations and indivisible mention glyphs have ink inside their measured bounds.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func documentMarksAndMentionKeepTheirMeasuredShape(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let label = "Ava Chen"
        let size = CGSize(width: 120, height: 40)
        let system = ComposerNativeEditor.textSystem()
        let editor = ComposerNativeEditorView(frame: system.frame, textContainer: system.container)
        editor.drawsBackground = false
        editor.documentDecoration = {
            ComposerDocumentDecoration(
                marks: [
                    ComposerDrawnMark(kind: .quoteBar, rect: CGRect(x: 5, y: 5, width: 3, height: 30)),
                    ComposerDrawnMark(kind: .codeBox, rect: CGRect(x: 18, y: 5, width: 30, height: 30)),
                    ComposerDrawnMark(kind: .inlineCode, rect: CGRect(x: 55, y: 10, width: 25, height: 20)),
                    ComposerDrawnMark(kind: .marker("1."), rect: CGRect(x: 93, y: 5, width: 20, height: 30)),
                ], block: (.gray, .black), inline: (.blue, .black, 1, 3), quote: .purple, marker: (font, .labelColor))
        }
        let glyph = ComposerMentionGlyph.render(label, font: font, ink: .white, fill: .blue)

        // Act
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in editor })
        if let output = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"] {
            let png = try #require(image.representation(using: .png, properties: [:]))
            let name = "native-marks-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
        let quote = try #require(image.colorAt(x: 13, y: 40))
        let code = try #require(image.colorAt(x: 65, y: 40))
        let inline = try #require(image.colorAt(x: 135, y: 40))
        let markerPixels = (186..<226).contains { x in
            (10..<70).contains { y in image.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0 }
        }

        // Assert
        #expect(quote.alphaComponent == 1 && code.alphaComponent == 1 && inline.alphaComponent == 1)
        #expect(markerPixels)
        #expect(glyph.image.size == glyph.bounds.size)
        #expect(glyph.bounds.width == (label as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 10)
        #expect(glyph.bounds.minY == font.descender - 1)
    }
}
