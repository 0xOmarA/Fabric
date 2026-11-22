import AppKit
import FabricComponents
import Testing

/// Every component that shows one line of text in a box draws that line in the middle of the box (the owner's reports
/// 2, 3, 6, 15 and 16 of 2026-11-22: "Are they incapable of making vertically centered text?"): the text's optical
/// middle, the middle of its capitals, and a field's insertion point lie within half a point of the box's middle, in
/// every size and state the gallery has. Measured from the component's own pixels (`CenteredTextProbe`).
@MainActor
@Suite
struct CenteredTextTests {
    /// The most the text's or the insertion point's middle may lie from the box's middle.
    static let tolerance: CGFloat = 0.5

    /// What is still off, or not yet readable, as of 2026-11-22 (`.build/reviews/owner-1122-U.md`, "Left"): each case
    /// is checked as a known issue, so it is reported the moment it is fixed (the known issue no longer occurs) and
    /// everything else stays held to the half point.
    static func knownOff(_ name: String, state: FieldState, appearance: ComponentGalleryAppearance) -> String? {
        let dark = appearance == .dark || appearance == .increasedDark
        switch (name, state) {
        case (_, .filledFocused) where dark && name != "signin-secure":
            return "the probe does not yet read text the field editor draws in a dark appearance"
        case ("signin-secure", .filledFocused):
            return "a secure field's bullets sit 0.73 pt above the box's middle while it is edited"
        case ("member-lookup", .placeholderFocused):
            return "the lookup's placeholder sits 2 pt above the middle while the field is edited"
        case ("toolbar-search", _) where dark:
            return "the toolbar search's text sits 0.74 pt below the middle in a dark appearance"
        default:
            return nil
        }
    }

    /// Checks `reading` against the half point, as a known issue where `knownOff` names one.
    static func expectCentred(_ reading: CenteredTextProbe.Reading, text: Bool = true, cursor: Bool, known: String?, _ context: String) {
        let check = {
            if text {
                #expect(abs(reading.textOffset ?? .infinity) <= Self.tolerance, "\(context): \(reading)")
            }
            if cursor {
                #expect(abs(reading.cursorOffset ?? .infinity) <= Self.tolerance, "\(context): \(reading)")
            }
        }
        if let known {
            withKnownIssue(Comment(rawValue: known), isIntermittent: false) { check() }
        } else {
            check()
        }
    }

    /// What a field shows and whether it has the keyboard.
    enum FieldState: CaseIterable, CustomTestStringConvertible {
        /// Empty, its placeholder shown, the keyboard elsewhere.
        case placeholder
        /// Empty with the keyboard in it, as a sign-in page opens.
        case placeholderFocused
        /// Holding text, the keyboard elsewhere.
        case filled
        /// Holding text with the keyboard in it.
        case filledFocused

        /// The state's name in the test's arguments.
        var testDescription: String { "\(self)" }
        /// Whether the field holds text.
        var filled: Bool { self == .filled || self == .filledFocused }
        /// Whether the field has the keyboard.
        var focused: Bool { self == .placeholderFocused || self == .filledFocused }
    }

    /// The sign-in pages' field (reports 2 and 3): the text field and the secure field, empty or filled, with the
    /// keyboard in it or not, at rest, focused and refused, in all four appearances: the placeholder's or the text's
    /// capitals and the insertion point lie in the middle of the 46 pt box.
    @Test(arguments: [false, true], FieldState.allCases)
    func signInFieldCentresItsLineAndItsInsertionPoint(secure: Bool, state: FieldState) throws {
        for appearance in ComponentGalleryAppearance.allCases {
            for look in [SetupEditorLook.rest, .focused, .refused] {
                // Arrange
                let (box, field) = Self.signInField(secure: secure, state: state, look: look, ink: .labelColor)
                let (blank, blankField) = Self.signInField(secure: secure, state: state, look: look, ink: .clear)

                // Act
                let reading = try CenteredTextProbe.read(
                    box, size: CGSize(width: 408, height: 54), appearance: appearance, box: { ($0 as? SetupFieldBoxView)?.controlRect ?? $0.bounds },
                    field: field, focused: state.focused, hidden: blank, hiddenField: blankField,
                    name: "signin-\(secure ? "secure" : "text")-\(state)-\(look)-\(appearance)")

                // Assert
                Self.expectCentred(
                    reading, cursor: true, known: Self.knownOff(secure ? "signin-secure" : "signin-text", state: state, appearance: appearance),
                    "\(appearance) \(look)")
            }
        }
    }

    /// The library's other components that show one line in a box, each in its sizes and states, in every appearance:
    /// the line's capitals lie in the middle of the box.
    @Test(arguments: Specimen.all)
    func everyOneLineComponentCentresItsText(specimen: Specimen) throws {
        for appearance in ComponentGalleryAppearance.allCases {
            // Arrange
            let view = specimen.make()

            // Act
            let reading = try CenteredTextProbe.read(
                view, size: specimen.size, appearance: appearance, box: specimen.box, hidden: specimen.makeHidden?(), name: "\(specimen.name)-\(appearance)")

            // Assert
            #expect(abs(reading.textOffset ?? .infinity) <= Self.tolerance, "\(specimen.name) \(appearance): \(reading)")
        }
    }

    /// The library's search and lookup fields (Details' member lookup, the toolbar's search, the reaction picker's
    /// search), empty or holding text, with the keyboard in them or not, in every appearance: the placeholder's or the
    /// text's capitals and the insertion point lie in the middle of the field.
    @Test(arguments: FieldSpecimen.all, FieldState.allCases)
    func everySearchFieldCentresItsLineAndItsInsertionPoint(specimen: FieldSpecimen, state: FieldState) throws {
        for appearance in ComponentGalleryAppearance.allCases {
            // Arrange
            let (view, field) = Self.searchField(specimen, state: state, ink: .labelColor)
            let (blank, blankField) = Self.searchField(specimen, state: state, ink: .clear)

            // Act
            let reading = try CenteredTextProbe.read(
                view, size: specimen.size, appearance: appearance, box: specimen.box, field: field, focused: state.focused, hidden: blank,
                hiddenField: blankField, name: "\(specimen.name)-\(state)-\(appearance)")

            // Assert
            Self.expectCentred(reading, cursor: true, known: Self.knownOff(specimen.name, state: state, appearance: appearance), "\(specimen.name) \(appearance)")
        }
    }

    /// New Message's To field (report 16): the recipient input on an empty first chip row, with its placeholder or a
    /// typed name, with the keyboard in it or not: its line and its insertion point lie in the middle of the 32 pt row.
    @Test(arguments: FieldState.allCases)
    func newMessageRecipientInputCentresItsLineInTheRow(state: FieldState) throws {
        for appearance in ComponentGalleryAppearance.allCases {
            // Arrange
            let (row, input) = Self.recipientRow(state: state, ink: .labelColor)
            let (blank, blankInput) = Self.recipientRow(state: state, ink: .clear)

            // Act
            let reading = try CenteredTextProbe.read(
                row, size: row.frame.size, appearance: appearance, field: input, focused: state.focused, hidden: blank, hiddenField: blankInput,
                name: "recipient-\(state)-\(appearance)")

            let (labelled, _) = Self.recipientRow(state: state, ink: .clear, labelInk: .labelColor)
            let (unlabelled, _) = Self.recipientRow(state: state, ink: .clear)
            let label = try CenteredTextProbe.read(labelled, size: labelled.frame.size, appearance: appearance, hidden: unlabelled)

            // Assert
            Self.expectCentred(reading, cursor: true, known: Self.knownOff("recipient", state: state, appearance: appearance), "\(appearance)")
            Self.expectCentred(label, cursor: false, known: nil, "\(appearance) the To label")
        }
    }

    /// The sign-in page's field box with its field, its text and placeholder in `ink`.
    static func signInField(secure: Bool, state: FieldState, look: SetupEditorLook, ink: NSColor) -> (SetupFieldBoxView, NSTextField) {
        let field: NSTextField = secure ? SetupProbeSecureField() : SetupProbeTextField()
        field.font = secure ? .systemFont(ofSize: 16) : CenteredTextProbe.lato(18)
        field.textColor = ink
        field.isEditable = true
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(string: CenteredTextProbe.sample, attributes: [.font: CenteredTextProbe.lato(18), .foregroundColor: ink])
        field.stringValue = state.filled ? CenteredTextProbe.sample : ""
        let box = SetupFieldBoxView(
            field: field, chrome: SetupProbe.chrome(), fallbackFont: CenteredTextProbe.lato(18),
            suffixContents: NSAttributedString.init(string:), labelForSuffix: { SetupProbe.Suffix($0) }, colours: SetupProbe.palette)
        box.editorLook = look
        return (box, field)
    }

    /// A search field specimen showing the sample as its placeholder or its text, both in `ink`, where its host puts it.
    static func searchField(_ specimen: FieldSpecimen, state: FieldState, ink: NSColor) -> (NSView, NSTextField) {
        let field = specimen.make(ink)
        if field.placeholderAttributedString?.string != CenteredTextProbe.sample {
            field.placeholderString = CenteredTextProbe.sample
        }
        field.stringValue = state.filled ? CenteredTextProbe.sample : ""
        return (specimen.host?(field) ?? field, field)
    }

    /// New Message's first chip row as the app builds it (`PeopleTokenField`): the "To:" label in `labelInk` and the
    /// recipient input on the kit's editor-line cell, its text and prompt in `ink`, the label's baseline on the input's.
    static func recipientRow(state: FieldState, ink: NSColor, labelInk: NSColor = .clear) -> (NSView, NSTextField) {
        let font = CenteredTextProbe.lato(18)
        let input = RecipientProbeField(string: state.filled ? CenteredTextProbe.sample : "")
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = font
        input.textColor = ink
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = true
        (input.cell as? EditorLineFieldCell)?.prompt = NSAttributedString(string: CenteredTextProbe.sample, attributes: [.font: font, .foregroundColor: ink])
        let row = FlippedProbeView(frame: CGRect(x: 0, y: 0, width: 400, height: PeopleTokenLayout.height))
        let label = NSTextField(labelWithString: "TO")
        label.font = font
        label.textColor = labelInk
        row.addSubview(label)
        row.addSubview(input)
        let unbounded = CGRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let editorHeight = ceil(input.cell?.cellSize(forBounds: unbounded).height ?? PeopleTokenLayout.height)
        let field = PeopleTokenLayout.arrange(chipWidths: [], editorTextWidth: 0, editorHeight: editorHeight, in: 340).field
        input.frame = field.offsetBy(dx: 60, dy: 0)
        label.sizeToFit()
        let baseline = input.frame.minY + input.firstBaselineOffsetFromTop
        label.frame.origin = CGPoint(x: 8, y: baseline - label.firstBaselineOffsetFromTop)
        return (row, input)
    }

    /// The lead's rule of 23:06 (report 16's lesson: a check of baseline arithmetic passed while the window drew the
    /// placeholder 5 pt above the typed text): for every field, the drawn ink of the resting placeholder, the placeholder
    /// with the keyboard in the field, the typed text at rest and while edited, and the insertion point lie within half
    /// a point of each other, in light and in dark.
    @Test(arguments: FieldFamily.all, [ComponentGalleryAppearance.light, .dark])
    func everyFieldDrawsPlaceholderTextAndCaretOnOneLine(family: FieldFamily, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        var middles: [String: CGFloat] = [:]

        // Act
        for state in FieldState.allCases {
            let (view, field) = family.build(state, .labelColor)
            let (blank, blankField) = family.build(state, .clear)
            let reading = try CenteredTextProbe.read(
                view, size: family.size, appearance: appearance, box: family.box, field: field, focused: state.focused, hidden: blank, hiddenField: blankField)
            if let text = reading.ink {
                middles["\(state) text"] = (text.lowerBound + text.upperBound) / 2
            }
            if state.focused, let caret = reading.cursor {
                middles["\(state) caret"] = caret.midY
            }
        }
        let spread = (middles.values.max() ?? .infinity) - (middles.values.min() ?? 0)

        // Assert
        let check = { #expect(middles.count >= 6 && spread <= Self.tolerance, "\(family.name) \(appearance): \(middles.sorted { $0.key < $1.key })") }
        if let known = family.knownSpread(appearance) {
            withKnownIssue(Comment(rawValue: known), isIntermittent: false) { check() }
        } else {
            check()
        }
    }

    /// A sidebar row's swipe actions (report 6), at their natural width with icons, at the equal width without, and on a
    /// narrow sidebar, in every appearance: each title's capitals lie in the middle of its coloured area, and each
    /// area's icon and title, as one group, lie in its middle across.
    @Test(arguments: [true, false], [1.0, 0.75, 0.55])
    func swipeActionsCentreTheirWordsInTheirAreas(rtl: Bool, share: Double) throws {
        for appearance in ComponentGalleryAppearance.allCases {
            for index in 0..<3 {
                // Arrange
                let actions: [RowSwipeActionsView.Action] = [
                    .init(title: "Hide Alerts", image: NSImage(systemSymbolName: "bell.slash.fill", accessibilityDescription: nil), fill: .systemIndigo, ink: .white) {},
                    .init(title: "Mark as Unread", image: NSImage(systemSymbolName: "message.badge.filled.fill", accessibilityDescription: nil), fill: .systemBlue, ink: .white) {},
                    .init(title: "Leave", image: NSImage(systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil), fill: .systemRed, ink: .white) {},
                ]
                let strip = RowSwipeActionsView(actions: rtl ? actions.reversed() : actions, font: CenteredTextProbe.lato(12, .bold))
                strip.cornerRadius = 6
                let size = CGSize(width: (strip.measuredWidth * share).rounded(), height: 28)
                strip.frame = CGRect(origin: .zero, size: size)
                strip.layoutSubtreeIfNeeded()

                // Act
                let group = try CenteredTextProbe.content(of: strip, size: size, appearance: appearance, in: strip.buttons[index].frame)
                let reading = try CenteredTextProbe.read(
                    strip, size: size, appearance: appearance, box: { ($0 as? RowSwipeActionsView)?.buttons[index].frame ?? .zero },
                    hide: { ($0 as? RowSwipeActionsView)?.buttons[index].attributedTitle = CenteredTextProbe.clear(($0 as? RowSwipeActionsView)?.buttons[index].attributedTitle ?? NSAttributedString()) },
                    name: "swipe-\(rtl)-\(share)-\(index)-\(appearance)")

                // Assert
                #expect(abs(reading.textOffset ?? .infinity) <= Self.tolerance, "\(appearance) action \(index): \(reading)")
                #expect(abs((group.map { ($0.lowerBound + $0.upperBound) / 2 } ?? .infinity) - strip.buttons[index].frame.midX) <= Self.tolerance,
                        "\(appearance) action \(index): icon and title \(String(describing: group)) in \(strip.buttons[index].frame)")
            }
        }
    }
}

/// One component in one size and state, as the check draws it.
struct Specimen: CustomTestStringConvertible, Sendable {
    /// What it is, in the test's arguments and its pictures.
    let name: String
    /// The size it is drawn at.
    let size: CGSize
    /// Builds it showing `CenteredTextProbe.sample`.
    let make: @MainActor @Sendable () -> NSView
    /// The box its text belongs in the middle of; its bounds when nil.
    var box: (@MainActor @Sendable (NSView) -> CGRect)?
    /// Builds it with transparent text, for a component that draws its text itself.
    var makeHidden: (@MainActor @Sendable () -> NSView)?

    /// The name in the test's arguments.
    var testDescription: String { name }

    /// Every specimen.
    static var all: [Specimen] {
        badges + pills + tabs + buttons
    }

    /// Search results' badge.
    static var buttons: [Specimen] {
        [
            Specimen(name: "search-result-badge", size: CGSize(width: 90, height: 16)) {
                let badge = SearchResultBadge(font: CenteredTextProbe.lato(10.5, .semibold), radius: 8) { _ in (.windowBackgroundColor, .labelColor) }
                badge.stringValue = CenteredTextProbe.sample
                badge.alignment = .center
                return badge
            },
        ]
    }

    /// Count badges: the sidebar's and tabs' notification count, Settings' count and a call's status capsule.
    static var badges: [Specimen] {
        let styles: [(String, CountBadgeStyle, CGFloat)] = [
            ("notification-18", .notification(height: 18, minimumWidth: 18, padding: 5), 13),
            ("notification-16", .notification(height: 16, minimumWidth: 16, padding: 4), 11),
            ("settings-count", .settingsCount, 12),
            ("call-status", .callStatus, 13),
        ]
        return styles.map { name, style, size in
            let measured = CGSize(width: 64, height: style.height)
            let badge = { @MainActor @Sendable (ink: NSColor) -> NSView in
                let badge = CountBadgeView(style: .hidden) { _ in CountBadgeColours(fill: .systemRed, ink: ink) }
                badge.show(style: style, digits: CountBadgeText(CenteredTextProbe.sample, font: CenteredTextProbe.lato(size, .bold)))
                return badge
            }
            return Specimen(name: "badge-\(name)", size: measured, make: { badge(.white) }, makeHidden: { badge(.clear) })
        }
    }

    /// Pill actions of Details and a profile, at rest, hovered and disabled.
    static var pills: [Specimen] {
        [PillAction.Placement.details, .profilePopover].flatMap { placement in
            ["rest", "hovered", "disabled"].map { state in
                Specimen(name: "pill-\(placement)-\(state)", size: CGSize(width: 140, height: 28)) {
                    let words = NSTextField(labelWithString: "")
                    words.font = CenteredTextProbe.lato(15, .bold)
                    let pill = PillAction(
                        placement: placement, words: words, height: 28, radius: 6, outlined: true, edge: CALayer(),
                        placeEdge: { _, _, _, _ in }, palette: { _, _, _ in PillAction.Palette(fill: .systemGray, text: .labelColor, glyph: .labelColor, outline: nil) })
                    pill.showPill(title: CenteredTextProbe.sample, image: nil, width: 0, menuImage: nil)
                    pill.isEnabled = state != "disabled"
                    pill.setPillHovered(state == "hovered")
                    return pill
                }
            }
        }
    }

    /// Details' section tabs, plain and with a count.
    static var tabs: [Specimen] {
        [nil, "4"].map { count in
            let tab = { @MainActor @Sendable (ink: NSColor) -> NSView in
                DetailsSectionTab(
                    title: CenteredTextProbe.sample, count: count, upgrade: nil, requestsWait: false, font: CenteredTextProbe.lato(15, .bold),
                    countFont: CenteredTextProbe.lato(15)
                ) { _ in DetailsSectionTab.Palette(normal: ink, active: ink, detail: ink, badge: .systemBlue) }
            }
            return Specimen(name: "details-tab-\(count ?? "plain")", size: CGSize(width: 120, height: 32), make: { tab(.labelColor) }, makeHidden: { tab(.clear) })
        }
    }
}

/// One kind of field, built in any state with its text in any ink, for the one-line comparison.
struct FieldFamily: CustomTestStringConvertible, Sendable {
    /// What it is.
    let name: String
    /// The size it is drawn at.
    let size: CGSize
    /// The box its line belongs in.
    var box: (@MainActor @Sendable (NSView) -> CGRect)?
    /// Builds the drawn view and its field in a state, text and placeholder in the colour given.
    let build: @MainActor @Sendable (CenteredTextTests.FieldState, NSColor) -> (NSView, NSTextField)

    /// The name in the test's arguments.
    var testDescription: String { name }

    /// Why this field's lines still differ in `appearance`, if they do (`CenteredTextTests.knownOff`).
    func knownSpread(_ appearance: ComponentGalleryAppearance) -> String? {
        let dark = appearance == .dark
        switch name {
        case "signin-text" where dark, "recipient" where dark:
            return "the probe does not yet read text the field editor draws in a dark appearance"
        case "reaction-search":
            return "Lato 15's line puts the caret 0.43 pt above the capitals' middle; on the half-point grid they lie 0.54 pt apart"
        case "signin-secure": return "a secure field's bullets sit 0.73 pt above the box's middle while it is edited"
        case "member-lookup": return "the lookup's placeholder sits 2 pt above the middle while the field is edited"
        case "toolbar-search" where dark: return "the toolbar search's text sits 0.74 pt below the middle in a dark appearance"
        default: return nil
        }
    }

    /// Every field kind.
    static var all: [FieldFamily] {
        [
            FieldFamily(name: "signin-text", size: CGSize(width: 408, height: 54), box: { ($0 as? SetupFieldBoxView)?.controlRect ?? $0.bounds }) { state, ink in
                CenteredTextTests.signInField(secure: false, state: state, look: .rest, ink: ink)
            },
            FieldFamily(name: "signin-secure", size: CGSize(width: 408, height: 54), box: { ($0 as? SetupFieldBoxView)?.controlRect ?? $0.bounds }) { state, ink in
                CenteredTextTests.signInField(secure: true, state: state, look: .rest, ink: ink)
            },
            FieldFamily(name: "recipient", size: CGSize(width: 400, height: PeopleTokenLayout.height)) { state, ink in
                CenteredTextTests.recipientRow(state: state, ink: ink)
            },
        ] + FieldSpecimen.all.map { specimen in
            FieldFamily(name: specimen.name, size: specimen.size, box: specimen.box) { state, ink in
                CenteredTextTests.searchField(specimen, state: state, ink: ink)
            }
        }
    }
}

/// One of the library's fields at one size.
struct FieldSpecimen: CustomTestStringConvertible, Sendable {
    /// What it is.
    let name: String
    /// The size it is drawn at.
    let size: CGSize
    /// The box the field's line belongs in the middle of, in the drawn view; the field's bounds when nil.
    var box: (@MainActor @Sendable (NSView) -> CGRect)?
    /// Builds it, its text and placeholder in the colour given.
    let make: @MainActor @Sendable (NSColor) -> NSTextField
    /// Puts the field where its host puts it and answers the view drawn; the field itself when nil.
    var host: (@MainActor @Sendable (NSTextField) -> NSView)?

    /// The name in the test's arguments.
    var testDescription: String { name }

    /// Every field specimen.
    static var all: [FieldSpecimen] {
        [
            FieldSpecimen(name: "member-lookup", size: CGSize(width: 300, height: 36)) { ink in
                MemberLookupField(
                    editorFont: CenteredTextProbe.lato(15),
                    palette: { _ in .init(ink: ink, fill: .windowBackgroundColor, edge: .separatorColor, placeholder: ink) },
                    magnifier: { _ in nil })
            },
            FieldSpecimen(name: "toolbar-search", size: CGSize(width: 400, height: 28)) { ink in
                let style = ToolbarSearchStyle(
                    font: CenteredTextProbe.lato(ToolbarSearchMetrics.font), expandedFont: CenteredTextProbe.lato(ToolbarSearchMetrics.expandedFont),
                    glyph: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil),
                    clearGlyph: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
                ) { _ in
                    ToolbarSearchPalette(
                        band: .systemPurple, query: ink, hint: ink, body: .labelColor, meta: .secondaryLabelColor, clearInk: .white,
                        tokenFill: .systemBlue, tokenInk: .white)
                }
                return ToolbarSearchField(style: style, height: 28, identifier: nil)
            },
            FieldSpecimen(name: "reaction-search", size: ReactionPickerChromeLayout.size, box: { _ in ReactionPickerChromeLayout(bounds: CGRect(origin: .zero, size: ReactionPickerChromeLayout.size)).searchBox }) { ink in
                let search = ReactionSearchField(string: "")
                search.style(placeholder: CenteredTextProbe.sample, font: CenteredTextProbe.lato(15), ink: ink, placeholderInk: ink)
                return search
            } host: { field in
                let layout = ReactionPickerChromeLayout(bounds: CGRect(origin: .zero, size: ReactionPickerChromeLayout.size))
                let root = FlippedProbeView(frame: CGRect(origin: .zero, size: ReactionPickerChromeLayout.size))
                root.addSubview(field)
                (field as? ReactionSearchField)?.place(in: layout.search, box: layout.searchBox)
                return root
            },
        ]
    }
}

/// The sign-in field's parts as the setup page builds them, with a plain palette.
@MainActor
enum SetupProbe {
    /// A palette with a distinct edge per state.
    static func palette(_ look: SetupEditorLook, _ appearance: NSAppearance) -> SetupEditorPalette {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let edge: NSColor = switch look {
        case .rest: .gray
        case .focused: .systemBlue
        case .refused: .systemRed
        }
        return SetupEditorPalette(fill: dark ? .black : .white, edge: edge, halo: look == .rest ? nil : edge.withAlphaComponent(0.3))
    }

    /// The continuous inside edge the setup page strokes.
    static func chrome() -> SetupEditorChrome {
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

    /// A suffix label, unused by these specimens.
    final class Suffix: NSTextField, SetupEditorSuffix {
        /// No inset.
        var textInset: CGFloat { 0 }
        /// Its natural width.
        var fittingWidth: CGFloat { intrinsicContentSize.width }

        /// A label of `text`.
        init(_ text: NSAttributedString) {
            super.init(frame: .zero)
            attributedStringValue = text
        }

        /// Built in code only.
        required init?(coder: NSCoder) { nil }
    }
}

/// A plain view drawn from the top, as the app's rows and forms are.
final class FlippedProbeView: NSView {
    /// Drawn from the top.
    override var isFlipped: Bool { true }
}

/// New Message's recipient input: the kit's field with the editor-line cell, as the app's `PeopleTokenInput` is.
final class RecipientProbeField: AccessibleTextFieldView {
    /// The editor-line cell.
    override class var cellClass: AnyClass? {
        get { EditorLineFieldCell.self }
        set {}
    }
}

/// The setup page's text field: the kit's field with the setup line cell, as the app's `SetupTextInput` is.
final class SetupProbeTextField: AccessibleTextFieldView {
    /// The setup line cell.
    override class var cellClass: AnyClass? {
        get { SetupLineTextCell.self }
        set {}
    }
}

/// The setup page's secure field: the kit's secure field with the setup line cell, as the app's `SetupSecureInput` is.
final class SetupProbeSecureField: AccessibleSecureFieldView {
    /// The setup line cell.
    override class var cellClass: AnyClass? {
        get { SetupLineSecureCell.self }
        set {}
    }
}
