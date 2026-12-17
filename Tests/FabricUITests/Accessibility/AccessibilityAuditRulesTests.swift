import FabricTestViews
import FabricComponents
import AppKit
import FabricUI
import Testing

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

    @Test func visibleButtonsNeedAnAccessibleAction() {
        let button = NSButton(title: "Edit", target: nil, action: nil)
        button.hideFromVoiceOver()
        let window = Self.window(holding: [button])
        let report = AccessibilityAudit.audit(window.contentView)
        #expect(report.findings.contains { if case .unreachable = $0 { true } else { false } })
    }

    /// A label given through `setVoiceOverLabel` is what VoiceOver reads of a symbol button, where one set on the
    /// control leaves the symbol's own words; a control hidden through `hideFromVoiceOver` leaves the tree with its
    /// cell, where one set not to be an element stays in it.
    @Test func helpersReachTheCellVoiceOverReads() {
        let named = Self.symbolButton()
        let plain = Self.symbolButton()
        let hidden = NSTextField(labelWithString: "Home")
        let flagged = NSTextField(labelWithString: "DMs")
        let window = Self.window(holding: [named, plain, hidden, flagged])

        named.setVoiceOverLabel("Call Options")
        plain.setAccessibilityLabel("Call Options")
        hidden.hideFromVoiceOver()
        flagged.setAccessibilityElement(false)
        let report = AccessibilityAudit.audit(window.contentView)
        let buttons = report.elements.filter { $0.role == .button }.map(\.label)
        let texts = (window.contentView?.accessibilityChildren() ?? []).compactMap { ($0 as? NSTextFieldCell)?.stringValue }

        #expect(buttons.count == 2)
        #expect(buttons.first == "Call Options")
        #expect(buttons.last == plain.image?.accessibilityDescription)
        #expect(texts == ["DMs"])
    }

    /// A `VoiceOverGroup` takes its members' cells out of the host's children and holds them in its place, named and
    /// with its role, each member naming the group as its parent.
    @Test func groupHoldsItsMembersInTheirPlace() {
        let host = RadioHost()
        _ = Self.window(holding: [host])

        let children = host.accessibilityChildren() ?? []
        let group = children.compactMap { $0 as? VoiceOverGroup }.first
        let members = group?.accessibilityChildren() ?? []

        #expect(children.count == 2, "\(children)")
        #expect(children.first is VoiceOverGroup)
        #expect(group?.accessibilityRole() == .tabGroup)
        #expect(group?.accessibilityLabel() == "Views")
        #expect(members.count == 2)
        #expect(members.allSatisfy { ($0 as? NSCell)?.accessibilityParent() as AnyObject? === group })
    }
}

@MainActor
private final class RadioHost: ProgrammaticView {
    let radios = [NSButton(radioButtonWithTitle: "Home", target: nil, action: nil), NSButton(radioButtonWithTitle: "DMs", target: nil, action: nil)]
    private var group: VoiceOverGroup?

    init() {
        super.init(frame: .zero)
        let plain = NSButton(title: "Create", target: nil, action: nil)
        for (index, view) in (radios + [plain]).enumerated() {
            view.frame = CGRect(x: 0, y: CGFloat(index) * 20, width: 100, height: 18)
            addSubview(view)
        }
        group = VoiceOverGroup(role: .tabGroup, label: "Views", host: self, members: radios)
    }

    override func accessibilityChildren() -> [Any]? {
        group?.gather(super.accessibilityChildren()) ?? super.accessibilityChildren()
    }
}
