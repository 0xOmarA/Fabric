import AppKit
import FabricComponents
import Foundation
import SwiftUI
import Testing

/// Offscreen proofs for the native field editor, its chrome, and both selection strips.
@MainActor
struct FieldAndStripTests {
    /// A second query can start before SwiftUI has had a chance to display the empty field.
    @Test func escapeEmptiesTheActiveSearchBeforeTheNextKeystroke() {
        let field = NSTextField()
        let editor = TextFieldEditor(TextFieldCallbacks(changed: { _ in }, focusChanged: { _ in }))
        editor.clearsSearchOnEscape = true
        let native = NSTextView()
        native.string = "thread 👋"
        let escape = #selector(NSResponder.cancelOperation(_:))
        #expect(editor.control(field, textView: native, doCommandBy: escape))
        #expect(native.string.isEmpty)
        #expect(!editor.control(field, textView: native, doCommandBy: escape))
        native.insertText("settings", replacementRange: native.selectedRange())
        #expect(native.string == "settings")
    }

    /// Both native field kinds pass editing and accessibility edits to the latest form without submitting on blur.
    @Test(arguments: [false, true])
    func nativeEditAndFocusFollowTheCurrentBinding(secure: Bool) {
        // Arrange
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        let record = EditorRecord()
        let editor = TextFieldEditor(TextFieldCallbacks(
            changed: { record.values.append($0) }, focusChanged: { record.focus.append($0) },
            submit: { record.submitted += 1 }, cancel: { record.cancelled += 1 }))
        let edit = Notification(name: NSControl.textDidChangeNotification, object: field)
        let native = NSTextView()

        // Act
        editor.install(on: field, label: "Initial label", value: "Initial entry", sendsCommands: !secure)
        editor.show("User value", in: field, enabled: true, label: "Current label")
        editor.controlTextDidBeginEditing(edit)
        editor.controlTextDidChange(edit)
        editor.controlTextDidEndEditing(edit)
        let beforeCommands = record.submitted
        let unhandled = editor.control(field, textView: native, doCommandBy: #selector(NSResponder.moveLeft(_:)))
        let returned = editor.control(field, textView: native, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let escaped = editor.control(field, textView: native, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        editor.show("", in: field, enabled: false, label: "Current label")

        // Assert
        #expect(record.values == ["User value"] && record.focus == [true, false])
        #expect(beforeCommands == 0 && record.submitted == 1 && record.cancelled == 1)
        #expect(!unhandled && returned && escaped)
        #expect(field.cell?.accessibilityLabel() == "Current label")
        #expect(field.stringValue.isEmpty && !field.isEnabled)
        #expect(secure ? field.target == nil : field.target === editor)
    }

    /// The measured area grows to its line cap and retains its lower limit for a short or cleared draft.
    @Test func wrappedEditorKeepsItsNativeLineLimits() {
        // Arrange
        let font = NSFont.systemFont(ofSize: 15)
        let field = NSTextField()
        field.font = font
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.lineBreakMode = .byWordWrapping
        let width: CGFloat = 80

        // Act
        field.stringValue = "One line"
        let line = TextFieldEditor.fittingSize(for: field, width: width, font: font, lines: nil)
        let minimum = TextFieldEditor.fittingSize(for: field, width: width, font: font, lines: 2...3)
        field.stringValue = String(repeating: "Several words that wrap in the field. ", count: 5)
        let maximum = TextFieldEditor.fittingSize(for: field, width: width, font: font, lines: 2...3)

        // Assert
        #expect(line.width == width && minimum.width == width && maximum.width == width)
        #expect(minimum.height == 2 * line.height)
        #expect(maximum.height == 3 * line.height)
    }

    /// C69's visible focus uses the focus edge for either size and loses it when the editor becomes disabled.
    @Test(arguments: ComponentGalleryAppearance.allCases, [TextFieldChromeVariant.line, .area])
    func textFieldsShareTheirFocusAndDisabledChrome(appearance: ComponentGalleryAppearance, variant: TextFieldChromeVariant) throws {
        // Arrange
        let innerHeight: CGFloat = 18
        let visibleHeight: CGFloat = variant == .line ? 36 : innerHeight + 26
        let canvas = CGSize(width: 120, height: visibleHeight + 8)

        // Act
        let idle = try Self.fieldFace(variant, innerHeight: innerHeight, canvas: canvas, appearance: appearance, focus: false, enabled: true)
        let focused = try Self.fieldFace(variant, innerHeight: innerHeight, canvas: canvas, appearance: appearance, focus: true, enabled: true)
        let disabled = try Self.fieldFace(variant, innerHeight: innerHeight, canvas: canvas, appearance: appearance, focus: true, enabled: false)
        let idleEdge = try Self.pixel(idle, x: 60, y: 4)
        let focusEdge = try Self.pixel(focused, x: 60, y: 4)
        let disabledEdge = try Self.pixel(disabled, x: 60, y: 4)

        // Assert
        #expect(idle.pixelsHigh == Int(canvas.height * 2))
        #expect(idleEdge == [255, 0, 0, 255])
        #expect(focusEdge == [0, 255, 255, 255])
        #expect(disabledEdge == idleEdge)
    }

    /// The native strip keeps the same selection over reorder and ignores disabled paths.
    @Test func nativeSegmentsSelectByIdentityAfterReuse() throws {
        // Arrange
        let record = EditorRecord()
        let strip = SegmentedControlView()
        let first = StripItem(id: "album", title: "Album")
        let blocked = StripItem(id: "blocked", title: "Blocked", isEnabled: false)
        let last = StripItem(id: "documents", title: "Documents")
        strip.show([first, blocked, last], selected: "album") { record.values.append($0) }
        strip.keyboardNavigation = { true }

        // Act
        let action = try #require(strip.action)
        let application = NSApplication.shared
        let initial = strip.selectedSegment
        strip.selectedSegment = 1
        _ = application.sendAction(action, to: strip.target, from: strip)
        strip.selectedSegment = 2
        _ = application.sendAction(action, to: strip.target, from: strip)
        strip.show([last, first, blocked], selected: "documents") { record.values.append($0) }
        let moved = strip.selectedSegment
        strip.isEnabled = false

        // Assert
        #expect(initial == 0 && moved == 0)
        #expect(strip.label(forSegment: moved) == "Documents")
        #expect(record.values == ["documents"])
        #expect(!strip.canBecomeKeyView)
    }

    /// Selecting another group moves exactly one underline while preserving the native views and accessible selection.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func tabsKeepTheirIdentityAndMoveTheUnderline(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let record = EditorRecord()
        let style = TabStripStyle(font: .systemFont(ofSize: 13, weight: .bold), spacing: 24, underlineGap: 7, underlineHeight: 2, underlineRadius: 1)
        let strip = TabStripView(style: style) { _ in TabStripColours(rest: .gray, selected: .white, underline: .cyan) }
        let items = [StripItem(id: "about", title: "About"), StripItem(id: "blocked", title: "Blocked", isEnabled: false), StripItem(id: "files", title: "Files")]
        strip.show(items, selected: "about") { record.values.append($0) }
        let about = try #require(strip.buttons.first)
        let files = try #require(strip.buttons.last)

        // Act
        let size = strip.intrinsicContentSize
        let before = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in strip })
        files.performClick(nil)
        strip.show(items, selected: "files") { record.values.append($0) }
        let after = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in strip })
        let oldLine = try Self.pixel(before, x: Int(about.frame.midX), y: before.pixelsHigh / 2 - 1)
        let erasedLine = try Self.pixel(after, x: Int(about.frame.midX), y: after.pixelsHigh / 2 - 1)
        let newLine = try Self.pixel(after, x: Int(files.frame.midX), y: after.pixelsHigh / 2 - 1)

        // Assert
        #expect(strip.buttons.first === about && strip.buttons.last === files)
        #expect(record.values == ["files"] && files.isAccessibilitySelected() && !about.isAccessibilitySelected())
        #expect(oldLine == [0, 255, 255, 255] && erasedLine.last == 0 && newLine == oldLine)
        #expect(StripSelection(items, selected: "about").adjacent(to: "about", forward: true) == "files")
    }

    /// A decorative symbol gets its own measured slot and leaves the tab's spoken name alone.
    @Test func tabsGiveSymbolsTheirOwnMeasuredSlot() throws {
        // Arrange
        let style = TabStripStyle(font: .systemFont(ofSize: 13, weight: .bold), spacing: 24, underlineGap: 7, underlineHeight: 2, underlineRadius: 1)
        let strip = TabStripView(style: style) { _ in TabStripColours(rest: .gray, selected: .white, underline: .cyan) }
        strip.show([StripItem(id: "files", title: "Files")], selected: "files") { _ in }
        let before = strip.intrinsicContentSize.width
        let glyph = NSImage(size: CGSize(width: 11, height: 11))

        // Act
        strip.show([StripItem(id: "files", title: "Files", image: glyph)], selected: "files") { _ in }
        let tab = try #require(strip.buttons.first)
        let after = strip.intrinsicContentSize.width

        // Assert
        #expect(after - before == 17)
        #expect(tab.cell?.accessibilityLabel() == "Files" && tab.isAccessibilitySelected())
    }

    /// The same SwiftUI chrome which wraps the real editor, with an empty editor-height slot.
    private static func fieldFace(
        _ variant: TextFieldChromeVariant, innerHeight: CGFloat, canvas: CGSize, appearance: ComponentGalleryAppearance, focus: Bool, enabled: Bool
    ) throws -> NSBitmapImageRep {
        try #require(ComponentGallery.bitmap(size: canvas, appearance: appearance) { _ in
            NSHostingView(rootView: Color.clear.frame(width: canvas.width - 32, height: innerHeight)
                .modifier(TextFieldChrome(
                    variant: variant, focused: focus, fill: Color(nsColor: .blue), outline: Color(nsColor: .red),
                    focus: Color(nsColor: .cyan), haloWidth: 4, haloOpacity: 0.3))
                .disabled(!enabled).padding(4))
        })
    }

    /// Reads a 2x RGBA sample off the main display.
    private static func pixel(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> [UInt8] {
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        let offset = y * 2 * image.bytesPerRow + x * 8
        try #require(offset + 4 <= data.count)
        return Array(data[offset..<(offset + 4)])
    }
}

/// Records only the current form action and focus states.
@MainActor
private final class EditorRecord {
    /// Submitted editor values or selected IDs.
    var values: [String] = []
    /// Entered and released focus.
    var focus: [Bool] = []
    /// Return or confirmation calls.
    var submitted = 0
    /// Escape calls.
    var cancelled = 0
}
