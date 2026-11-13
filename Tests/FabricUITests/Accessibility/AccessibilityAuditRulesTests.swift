import AppKit
import FabricUI
import Testing

/// One of DESIGN.md 3.32's rules the audit checks, planted as a defect and in its fixed form.
enum PlantedRule: String, CaseIterable, Sendable {
    /// A label set on a symbol button's control, which never reaches the cell VoiceOver reads.
    case labelOnTheControl
    /// A titled button whose cell reads another label.
    case labelBesideTheTitle
    /// A symbol button whose tooltip is another action's.
    case tooltipOfAnotherAction
    /// A symbol button with no tooltip.
    case noTooltip
    /// An element with no role.
    case noRole
    /// An image with no name.
    case unnamedImage
    /// An image read by its symbol's words.
    case symbolWords
    /// A radio button outside a named group.
    case looseRadio
    /// A table without a name.
    case unnamedTable
    /// A button inside an element that hides its children.
    case unreachableButton
    /// A symbol button that reads its key.
    case keyInTheLabel
    /// A role set on a button's control, which never reaches the cell VoiceOver reads (a pop-up read as a button).
    case roleOnTheControl
    /// A button that draws its title in a label inside it and reads other words ("Message Alice" for "Message").
    case labelBesideTheDrawnTitle
    /// A button that shows, hidden from VoiceOver with no named reason.
    case hiddenButton
    /// Image-only radio buttons with no tooltip, outside a named group.
    case looseChoiceRows
}

/// FabricUI's accessibility audit (ES 1.8.9; DESIGN.md 3.32.3) over planted views: each rule reports its defect and
/// passes the fixed form, and the helpers that name, hide and group controls for VoiceOver reach the cell VoiceOver
/// reads.
@MainActor
struct AccessibilityAuditRulesTests {
    /// A window whose content view holds `views`, so the accessibility tree is the one VoiceOver walks.
    static func window(holding views: [NSView]) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        var x: CGFloat = 10
        for view in views {
            view.frame = CGRect(x: x, y: 10, width: 120, height: 60)
            window.contentView?.addSubview(view)
            x += 130
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// A symbol-only button showing `symbol`.
    static func symbolButton(_ symbol: String = "chevron.down") -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: nil, action: nil)
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        return button
    }

    /// The views that plant `rule`'s defect, or its fixed form.
    static func views(for rule: PlantedRule, fixed: Bool) -> [NSView] {
        switch rule {
        case .labelOnTheControl:
            let button = symbolButton()
            button.toolTip = "Call Options"
            if fixed {
                button.setVoiceOverLabel("Call Options")
            } else {
                button.setAccessibilityLabel("Call Options")
            }
            return [button]
        case .labelBesideTheTitle:
            let button = NSButton(title: "Threads", target: nil, action: nil)
            button.setVoiceOverLabel(fixed ? "Threads" : "Left speech bubble")
            return [button]
        case .tooltipOfAnotherAction, .noTooltip:
            let button = symbolButton()
            button.setVoiceOverLabel("Call Options")
            button.toolTip = fixed ? "Call Options" : rule == .noTooltip ? nil : "Alerts"
            return [button]
        case .noRole:
            let view = NSView()
            view.setAccessibilityElement(true)
            view.setAccessibilityLabel("Name, Room 0")
            if fixed {
                view.setAccessibilityRole(.group)
            }
            return [view]
        case .unnamedImage, .symbolWords:
            let image = NSImageView(image: NSImage(systemSymbolName: "lock", accessibilityDescription: nil) ?? NSImage())
            if rule == .unnamedImage {
                image.image = NSImage(size: NSSize(width: 12, height: 12))
            }
            if fixed {
                image.hideFromVoiceOver()
            }
            return [image]
        case .looseRadio:
            let host = RadioHost(fixed: fixed)
            return [host]
        case .unnamedTable:
            let scroll = NSScrollView()
            let table = NSTableView()
            table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
            table.headerView = nil
            scroll.documentView = table
            if fixed {
                table.setAccessibilityLabel("Rooms")
            }
            return [scroll]
        case .unreachableButton:
            let host = ClosedGroup(fixed: fixed)
            return [host]
        case .keyInTheLabel:
            let button = symbolButton()
            button.toolTip = "Bold ⌘B"
            button.setVoiceOverLabel(fixed ? VoiceOverText.withoutKeys("Bold ⌘B") : "Bold ⌘B")
            return [button]
        case .roleOnTheControl:
            let button = NSButton(title: "Everyone", target: nil, action: nil)
            if fixed {
                button.setVoiceOverRole(.popUpButton)
            } else {
                button.setAccessibilityRole(.popUpButton)
            }
            return [button]
        case .labelBesideTheDrawnTitle:
            let button = DrawnTitleButton(words: "Message")
            if fixed {
                button.setVoiceOverLabel("Message")
                button.setVoiceOverHelp("Message Alice")
            } else {
                button.setVoiceOverLabel("Message Alice")
            }
            return [button]
        case .hiddenButton:
            let button = NSButton(title: "Retry", target: nil, action: nil)
            if fixed {
                button.hideFromVoiceOver(because: .rowAction)
            } else {
                button.hideFromVoiceOver()
            }
            return [button]
        case .looseChoiceRows:
            let rows = ["Anyone", "Only invited people"].map { FormChoiceRow(title: $0, line: nil, selected: $0 == "Anyone", target: nil, action: nil) }
            if !fixed {
                rows.forEach { $0.radio.toolTip = nil }
                return [FormKit.column(rows, spacing: 4)]
            }
            return [FormChoiceList(question: "Who can join", rows: rows, spacing: 4)]
        }
    }

    /// Whether `finding` is the one `rule` plants.
    static func isPlanted(_ finding: AuditFinding, by rule: PlantedRule) -> Bool {
        switch (rule, finding) {
        case (.labelOnTheControl, .labelNotOnCell): true
        case (.labelBesideTheTitle, .labelIsNotTitle): true
        case (.tooltipOfAnotherAction, .tooltipDoesNotStartWithLabel), (.noTooltip, .tooltipDoesNotStartWithLabel): true
        case (.noRole, .unknownRole): true
        case (.unnamedImage, .unnamedImage): true
        case (.symbolWords, .symbolName(_, "lock")): true
        case (.looseRadio, .looseRadioButton): true
        case (.unnamedTable, .unnamedList): true
        case (.unreachableButton, .unreachable): true
        case (.keyInTheLabel, .keyInLabel): true
        case (.roleOnTheControl, .roleNotOnCell(_, "AXPopUpButton")): true
        case (.labelBesideTheDrawnTitle, .labelIsNotTitle(_, "Message Alice", "Message")): true
        case (.hiddenButton, .unreachable): true
        case (.looseChoiceRows, .looseRadioButton): true
        default: false
        }
    }

    /// Each rule reports its planted defect and nothing in the fixed form.
    @Test(arguments: PlantedRule.allCases)
    func eachRuleFlagsItsDefectAndPassesTheFix(_ rule: PlantedRule) {
        // Arrange
        let planted = Self.window(holding: Self.views(for: rule, fixed: false))
        let fixed = Self.window(holding: Self.views(for: rule, fixed: true))

        // Act
        let flagged = AccessibilityAudit.audit(planted.contentView).findings
        let clean = AccessibilityAudit.audit(fixed.contentView).findings

        // Assert
        #expect(flagged.contains { Self.isPlanted($0, by: rule) }, "\(flagged)")
        #expect(clean.isEmpty, "\(clean)")
    }

    /// The loose choice rows trip both rules of an image-only radio: no tooltip that starts with its label, and no named
    /// group; in a `FormChoiceList` each radio reads inside the group named after the question.
    @Test func choiceRowsReadInsideTheirQuestionsGroup() {
        // Arrange
        let loose = Self.window(holding: Self.views(for: .looseChoiceRows, fixed: false))
        let grouped = Self.window(holding: Self.views(for: .looseChoiceRows, fixed: true))

        // Act
        let flagged = AccessibilityAudit.audit(loose.contentView)
        let clean = AccessibilityAudit.audit(grouped.contentView)

        // Assert
        #expect(flagged.findings.contains { if case .tooltipDoesNotStartWithLabel = $0 { true } else { false } }, "\(flagged.findings)")
        #expect(clean.elements.filter { $0.role == .radioButton }.map(\.group) == ["Who can join", "Who can join"])
    }

    /// A key glyph in content is no key the control reads (DESIGN.md 3.32.3): a row whose message says "press ⌘K", a
    /// button named after a conversation called "⇧ club", and a title with a glyph inside it are no finding, while a
    /// control whose label ends in its key still is.
    @Test func keysInContentAreNoFinding() {
        // Arrange
        let row = NSView()
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.row)
        row.setAccessibilityLabel("Alice, press ⌘K to search, 3:04 PM")
        let message = NSView()
        message.setAccessibilityElement(true)
        message.setAccessibilityRole(.row)
        message.setAccessibilityLabel("Alice, the key is ⌘K")
        let club = NSButton(title: "⇧ club", target: nil, action: nil)
        let tips = NSButton(title: "⌘K tips", target: nil, action: nil)
        let bold = Self.symbolButton()
        bold.toolTip = "Bold ⌘B"
        bold.setVoiceOverLabel("Bold ⌘B")
        let window = Self.window(holding: [row, message, club, tips, bold])

        // Act
        let keys = AccessibilityAudit.audit(window.contentView).findings.compactMap { finding -> String? in
            if case .keyInLabel(_, let label) = finding { label } else { nil }
        }

        // Assert
        #expect(keys == ["Bold ⌘B"])
    }

    /// A label given through `setVoiceOverLabel` is what VoiceOver reads of a symbol button, where one set on the
    /// control leaves the symbol's own words; a control hidden through `hideFromVoiceOver` leaves the tree with its
    /// cell, where one set not to be an element stays in it.
    @Test func helpersReachTheCellVoiceOverReads() {
        // Arrange
        let named = Self.symbolButton()
        let plain = Self.symbolButton()
        let hidden = NSTextField(labelWithString: "Home")
        let flagged = NSTextField(labelWithString: "DMs")
        let window = Self.window(holding: [named, plain, hidden, flagged])

        // Act
        named.setVoiceOverLabel("Call Options")
        plain.setAccessibilityLabel("Call Options")
        hidden.hideFromVoiceOver()
        flagged.setAccessibilityElement(false)
        let report = AccessibilityAudit.audit(window.contentView)
        let buttons = report.elements.filter { $0.role == .button }.map(\.label)
        let texts = (window.contentView?.accessibilityChildren() ?? []).compactMap { ($0 as? NSTextFieldCell)?.stringValue }

        // Assert
        #expect(buttons.count == 2)
        #expect(buttons.first == "Call Options")
        #expect(AccessibilityAudit.symbolWords.contains(buttons.last ?? ""), "\(buttons)")
        #expect(texts == ["DMs"])
    }

    /// A `VoiceOverGroup` takes its members' cells out of the host's children and holds them in its place, named and
    /// with its role, each member naming the group as its parent.
    @Test func groupHoldsItsMembersInTheirPlace() {
        // Arrange
        let host = RadioHost(fixed: true)
        _ = Self.window(holding: [host])

        // Act
        let children = host.accessibilityChildren() ?? []
        let group = children.compactMap { $0 as? VoiceOverGroup }.first
        let members = group?.accessibilityChildren() ?? []

        // Assert
        #expect(children.count == 2, "\(children)")
        #expect(children.first is VoiceOverGroup)
        #expect(group?.accessibilityRole() == .tabGroup)
        #expect(group?.accessibilityLabel() == "Views")
        #expect(members.count == 2)
        #expect(members.allSatisfy { ($0 as? NSCell)?.accessibilityParent() as AnyObject? === group })
    }
}

/// Two radio buttons and a plain button; in the fixed form the radio buttons sit in a `VoiceOverGroup` named "Views".
@MainActor
final class RadioHost: NSView {
    /// The radio buttons.
    let radios = [NSButton(radioButtonWithTitle: "Home", target: nil, action: nil), NSButton(radioButtonWithTitle: "DMs", target: nil, action: nil)]
    /// The group, in the fixed form.
    private var group: VoiceOverGroup?

    /// A host, its radio buttons grouped when `fixed`.
    init(fixed: Bool) {
        super.init(frame: .zero)
        let plain = NSButton(title: "Create", target: nil, action: nil)
        for (index, view) in (radios + [plain]).enumerated() {
            view.frame = CGRect(x: 0, y: CGFloat(index) * 20, width: 100, height: 18)
            addSubview(view)
        }
        if fixed {
            group = VoiceOverGroup(role: .tabGroup, label: "Views", host: self, members: radios)
        }
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The children, the radio buttons in their group in the fixed form.
    override func accessibilityChildren() -> [Any]? {
        group?.gather(super.accessibilityChildren()) ?? super.accessibilityChildren()
    }
}

/// A named group holding a button; in the planted form it reads no children, so the button that shows is unreachable.
@MainActor
final class ClosedGroup: NSView {
    /// Whether it reads its children.
    private let fixed: Bool

    /// A group holding a titled button.
    init(fixed: Bool) {
        self.fixed = fixed
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Card")
        let button = NSButton(title: "Edit", target: nil, action: nil)
        button.frame = CGRect(x: 0, y: 0, width: 80, height: 24)
        addSubview(button)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Its children, none in the planted form.
    override func accessibilityChildren() -> [Any]? {
        fixed ? super.accessibilityChildren() : []
    }
}

/// A borderless button with no title that draws `words` in a label inside it, as the profile card's buttons do, and
/// an initial in a label hidden from VoiceOver, as a monogram's, which is part of its picture and no title.
@MainActor
final class DrawnTitleButton: NSButton {
    /// A button drawing `words` after a monogram's initial.
    init(words: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 120, height: 28))
        isBordered = false
        title = ""
        let initial = NSTextField(labelWithString: "A")
        initial.frame = CGRect(x: 2, y: 4, width: 10, height: 18)
        initial.hideFromVoiceOver()
        addSubview(initial)
        let label = NSTextField(labelWithString: words)
        label.frame = CGRect(x: 14, y: 4, width: 100, height: 18)
        addSubview(label)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}
