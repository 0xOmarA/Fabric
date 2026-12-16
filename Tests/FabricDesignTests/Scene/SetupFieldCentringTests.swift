import AppKit
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Where the text sits in the setup window's bordered text boxes (DESIGN 3.22.2; Slack `states/002`). In every state a
/// person sees (the placeholder, typed text at rest, text being edited, a secure field's bullets) the ink's centre and
/// the insertion point's centre are within 0.5 pt of the box's centre, and a click moves neither: Slack's 002 box has
/// its capitals' top 16.5 pt below the top edge and its baseline 16.0 pt above the bottom edge, the cap height's centre
/// 0.25 pt below the box's. A suffix (":example.org") sits on the typed text's line: its colon's foot on the text's
/// baseline.
///
/// Every field of every page the setup window's renders draw (sign-in, the account-creation stages, the password
/// reset, every first-run step, the recovery key entry) is drawn by the production `SetupWindowController` and read from
/// its 2x bitmap (`cacheDisplay`, no screen capture); the insertion point is the field editor's line for the end of the
/// text, which is the line its insertion point spans. Capitals without descenders ("HXEH") stand for typed text and
/// placeholders, so the ink's top is the cap height and its bottom the baseline.
@MainActor
@Suite
struct SetupFieldCentringTests {
    /// The text measured: capitals only, so the ink spans exactly the cap height.
    static let capitals = "HXEH"
    /// The secret typed into a secure field.
    static let secret = "secret"
    /// How far a centre may sit from the box's centre, and how far a state's line may sit from another's.
    static let tolerance: CGFloat = 0.5

    /// One measured state of one field.
    struct Reading: CustomStringConvertible {
        /// Which page and field.
        let field: String
        /// Which state.
        let state: String
        /// The ink's top below the box's top edge, in points.
        let inkTop: CGFloat
        /// The box's bottom edge below the ink's bottom, in points.
        let inkBottom: CGFloat
        /// The ink's centre less the box's centre, in points (positive: lower).
        let inkOffset: CGFloat
        /// The insertion point's centre less the box's centre, while editing.
        let caretOffset: CGFloat?
        /// The suffix's ink top and bottom, when the field has a suffix.
        let suffix: (top: CGFloat, bottom: CGFloat)?

        /// One line of the measurement.
        var description: String {
            let caret = caretOffset.map { ", insertion point \(Self.points($0)) pt" } ?? ""
            let suffixText = suffix.map { ", suffix top \(Self.points($0.top)) pt bottom \(Self.points($0.bottom)) pt" } ?? ""
            return "\(field) · \(state): ink top \(Self.points(inkTop)) pt, bottom \(Self.points(inkBottom)) pt, centre \(Self.points(inkOffset)) pt\(caret)\(suffixText)"
        }

        /// `value` to two decimals.
        static func points(_ value: CGFloat) -> String {
            "\((value * 100).rounded() / 100)"
        }
    }

    /// Every page the setup window's renders draw, and the first-run recovery key entry.
    static func pages() throws -> [(String, SetupPage)] {
        let named = SetupContext(serverName: "example.org", values: [.server: "example.org"])
        let plans = [true, false].map { FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: $0) }
        let firstRun = plans.flatMap { plan in
            plan.steps.map { step in (SetupWindowRenders.name(of: step), plan.page(step, recoveryKey: "EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd")) }
        }
        let recovery = SetupPage(
            layout: .step, header: .none, title: "Enter your recovery key", body: .plain("Enter it."),
            parts: [.field(SetupField(.recoveryKey, placeholder: "Recovery key or passphrase", kind: .secure))],
            footer: SetupFooter(trailing: SetupFooterButton(SetupCopy.continueButton, action: .submitRecoveryKey)))
        return try SetupRenderPages.signIn() + SetupRenderPages.stages() + SetupRenderPages.reset(named) + firstRun + [("first-run-recovery-key", recovery)]
    }

    /// Every field of every page in every state; a field that looks the same on another page (same identity, kind,
    /// layout and suffix) is measured once.
    static func readings(_ pages: [(String, SetupPage)]) throws -> [Reading] {
        var readings: [Reading] = []
        var seen: Set<String> = []
        for (pageName, page) in pages {
            for field in page.fields {
                let key = "\(field.id) \(field.kind) \(page.layout) \(field.suffix ?? "")"
                guard seen.insert(key).inserted else {
                    continue
                }
                let states = field.kind == .secure ? ["placeholder", "bullets at rest", "bullets while editing"] : ["placeholder", "typed at rest", "editing"]
                for state in states {
                    if let result = try Self.reading(field, of: page, state: state, name: "\(pageName) · \(field.id)") {
                        readings.append(result)
                    }
                }
            }
        }
        return readings
    }

    /// The rendered field on this page in the requested state.
    static func reading(_ input: SetupField, of page: SetupPage, state: String, name: String) throws -> Reading? {
        let controller = SetupWindowController(page: page, appIcon: nil, options: .fixed(.standard))
        let window = try #require(controller.window)
        defer { window.close() }
        let view = controller.pageView
        let field = try #require(view.field(input.id))
        let box = try #require(view.box(of: input.id))
        let secure = field is NSSecureTextField
        if state == "placeholder" {
            // Fields named by a persistent caption can have an empty hint. They draw no placeholder to measure.
            let hint = try #require(field.placeholderAttributedString)
            guard hint.length > 0 else {
                WindowRenderer.settle(window, view)
                #expect(view.column.subviews.contains { label in
                    (label as? SetupLabel)?.stringValue == input.placeholder && !label.isHidden && !label.frame.isEmpty
                }, "\(name) needs a caption or a placeholder")
                return nil
            }
            let placeholder = NSMutableAttributedString(attributedString: hint)
            placeholder.replaceCharacters(in: NSRange(location: 0, length: placeholder.length), with: Self.capitals)
            field.placeholderAttributedString = placeholder
            field.stringValue = ""
            window.makeFirstResponder(nil)
        } else {
            field.stringValue = secure ? Self.secret : Self.capitals
            if state.contains("editing") {
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
            } else {
                window.makeFirstResponder(nil)
            }
        }
        box.needsLayout = true
        WindowRenderer.settle(window, view)
        let halo = (box.bounds.width - box.boxFrame.width) / 2
        return try Self.measure(view.convert(box.bounds.insetBy(dx: halo, dy: halo), from: box), suffixLabel: box.suffixLabel, field: field, in: view, field: name, state: state)
    }

    /// The ink inside the box `rect` (in `view`'s coordinates) and, while `field` is being edited, its insertion point,
    /// from `view`'s 2x bitmap.
    static func measure(_ rect: CGRect, suffixLabel: NSTextField?, field: NSTextField, in view: NSView, field name: String, state: String) throws -> Reading {
        let bitmap = try WindowRenderer.snapshot(view, scale: 2)
        let top = view.isFlipped ? rect.minY : view.bounds.height - rect.maxY
        let bottom = top + rect.height
        let centre = (top + bottom) / 2
        let textFrame = view.convert(field.bounds, from: field)
        let fill = Self.luminance(bitmap, x: Int((rect.minX + 4) * 2), y: Int(centre * 2))
        let textEnd = suffixLabel.map { view.convert($0.bounds, from: $0).minX } ?? textFrame.maxX
        let ink = try #require(
            Self.inkRows(bitmap, columns: Int((textFrame.minX + 1) * 2)..<Int((min(textFrame.maxX, textEnd) - 1) * 2), top: top, bottom: bottom, fill: fill),
            "no ink in \(name) · \(state)")
        var suffix: (top: CGFloat, bottom: CGFloat)?
        if let label = suffixLabel, !field.stringValue.isEmpty {
            let frame = view.convert(label.bounds, from: label)
            let colon = frame.minX + (label.cell?.drawingRect(forBounds: label.bounds).minX ?? 0) + 2
            if let rows = Self.inkRows(bitmap, columns: Int((colon - 1) * 2)..<Int((colon + 4) * 2), top: top, bottom: bottom, fill: fill) {
                suffix = (rows.first - top, bottom - rows.last)
            }
        }
        var caret: CGFloat?
        if let editor = field.currentEditor() as? NSTextView, let font = editor.font {
            let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
            let origin = editor.textContainerOrigin
            let line = editor.isFlipped
                ? CGRect(x: origin.x, y: origin.y, width: 1, height: lineHeight)
                : CGRect(x: origin.x, y: editor.bounds.height - origin.y - lineHeight, width: 1, height: lineHeight)
            let inView = view.convert(line, from: editor)
            let caretTop = view.isFlipped ? inView.minY : view.bounds.height - inView.maxY
            caret = caretTop + inView.height / 2 - centre
        }
        return Reading(
            field: name, state: state, inkTop: ink.first - top, inkBottom: bottom - ink.last, inkOffset: (ink.first + ink.last) / 2 - centre,
            caretOffset: caret, suffix: suffix)
    }

    /// The first and last inked rows, in points, among `columns` between the box's edges. A column inked for 18 pt or
    /// more is an insertion point AppKit happened to draw, not a glyph, and is left out.
    static func inkRows(_ bitmap: NSBitmapImageRep, columns: Range<Int>, top: CGFloat, bottom: CGFloat, fill: CGFloat) -> (first: CGFloat, last: CGFloat)? {
        let rows = Int(top * 2) + 4..<Int(bottom * 2) - 4
        var first: Int?
        var last: Int?
        for x in columns {
            let inked = rows.filter { y in abs(Self.luminance(bitmap, x: x, y: y) - fill) > 0.25 }
            guard let columnTop = inked.first, let columnBottom = inked.last, columnBottom - columnTop < 36 else {
                continue
            }
            first = min(first ?? columnTop, columnTop)
            last = max(last ?? columnBottom, columnBottom)
        }
        guard let first, let last else {
            return nil
        }
        return (CGFloat(first) / 2, CGFloat(last) / 2 + 0.5)
    }

    /// The luminance of one pixel, 0 to 1.
    static func luminance(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
        guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            return 1
        }
        return 0.299 * colour.redComponent + 0.587 * colour.greenComponent + 0.114 * colour.blueComponent
    }

    /// Settings' inputs in their chrome: the secure input (`PrefsSecureInput`: Enter Recovery Key…, the password
    /// sheets), the one-line text input (`PrefsTextInput`, and the status message, a session's rename and a row's
    /// draft, which put a `TextField` in the same chrome) and the text area (`PrefsTextArea`), each empty with its
    /// placeholder, holding text at rest and while editing.
    static func prefsReadings() throws -> [Reading] {
        let secure = try ["bullets at rest", "bullets while editing"].map { state in
            try Self.prefsReading(AnyView(PrefsSecureInput("Recovery key", text: .constant(Self.secret))), name: "Settings recovery key", state: state)
        }
        let plain = try ["placeholder", "typed at rest", "editing"].flatMap { state in
            let text = state == "placeholder" ? "" : Self.capitals
            return [
                try Self.prefsReading(AnyView(PrefsTextInput(Self.capitals, text: .constant(text))), name: "Settings text input", state: state),
                try Self.prefsReading(AnyView(PrefsTextArea(Self.capitals, text: .constant(text))), name: "Settings text area", state: state),
            ]
        }
        return secure + plain
    }

    /// `input` in a hosting view at its own height, measured in `state`.
    static func prefsReading(_ input: AnyView, name: String, state: String) throws -> Reading {
        let host = NSHostingView(rootView: input.frame(width: 320))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
        window.contentView = content
        content.addSubview(host)
        host.frame = NSRect(x: 20, y: 24, width: 320, height: host.fittingSize.height)
        content.layoutSubtreeIfNeeded()
        let field = try #require(Self.editableField(in: host), "no field in \(name)")
        if state.contains("editing") {
            window.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        }
        WindowRenderer.settle(window, content)
        return try Self.measure(content.convert(host.bounds, from: host), suffixLabel: nil, field: field, in: content, field: name, state: state)
    }

    /// The first editable text field under `view`.
    static func editableField(in view: NSView) -> NSTextField? {
        for subview in view.subviews {
            if let field = subview as? NSTextField, field.isEditable {
                return field
            }
            if let found = editableField(in: subview) {
                return found
            }
        }
        return nil
    }

    /// Every field's placeholder, text, bullets and insertion point are centred in its box within 0.5 pt in every
    /// state, a click moves none of them, and a suffix sits on the text's line.
    @Test func everySetupFieldCentresItsLineInEveryState() throws {
        // Arrange
        let pages = try Self.pages()

        // Act
        let readings = try Self.readings(pages) + Self.prefsReadings()

        // Assert
        #expect(pages.count > 40)
        #expect(Set(readings.map(\.field)).count >= 10)
        for reading in readings {
            #expect(abs(reading.inkOffset) <= Self.tolerance, "\(reading)")
            if let caret = reading.caretOffset {
                #expect(abs(caret) <= Self.tolerance, "\(reading)")
            }
            if let suffix = reading.suffix {
                #expect(abs(suffix.bottom - reading.inkBottom) <= Self.tolerance, "the suffix's colon sits on the text's baseline: \(reading)")
            }
        }
        for group in Dictionary(grouping: readings.filter { $0.state != "placeholder" }, by: \.field).values {
            let lines = group.map(\.inkOffset)
            #expect((lines.max() ?? 0) - (lines.min() ?? 0) <= Self.tolerance, "\(group)")
        }
    }
}
