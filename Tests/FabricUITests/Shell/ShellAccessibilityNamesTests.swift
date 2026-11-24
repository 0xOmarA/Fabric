import AppKit
import FabricCore
import FabricUI
import Testing

/// What VoiceOver reads of the shell's toolbar, docked call bar and header title (DESIGN.md 3.32.2 to 3.32.4), each read
/// through the in-process `AccessibilityAudit` the render harness runs: Back, Forward, the search field and Help are the
/// toolbar's own elements, with no unnamed group of AppKit's around them; the docked call bar is a group named for
/// the call and its duration, holding Show Call Window under its own name, which its tooltip starts with; and the
/// header's plain title, in a preview or an invite, is the conversation's heading, read once.
@MainActor
struct ShellAccessibilityNamesTests {
    /// The view a window's content and toolbar share: the frame view, from which the render harness audits a window.
    static func frameView(of window: NSWindow) -> NSView? {
        guard let content = window.contentView, let close = window.standardWindowButton(.closeButton) else {
            return nil
        }
        return content.ancestorShared(with: close)
    }

    /// Every view under `root`, `root` first.
    static func views(under root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(views(under:))
    }

    /// Every accessibility element in the tree below `node`, in tree order, the way the audit walks it.
    static func elements(under node: Any, depth: Int = 0) -> [any NSAccessibilityProtocol] {
        guard depth < AccessibilityAudit.depthLimit, let element = node as? any NSAccessibilityProtocol else {
            return []
        }
        if let view = node as? NSView, view.isHiddenOrHasHiddenAncestor {
            return []
        }
        let own: [any NSAccessibilityProtocol] = element.isAccessibilityElement() ? [element] : []
        return own + (element.accessibilityChildren() ?? []).flatMap { elements(under: $0, depth: depth + 1) }
    }

    /// The main window's toolbar in the shell's window, offscreen, laid out and displayed as the renderer settles it:
    /// AppKit's item viewer around the band, an unnamed group with its own "Remove from toolbar" action, is out of the
    /// accessibility tree, so the audit of the frame view finds nothing in the toolbar and Back, Forward, the search
    /// field and Help are the toolbar's own elements under their names. The toolbar hidden and shown again builds the
    /// item and its viewer anew, and the new viewer is out of the tree too.
    @Test func toolbarBandControlsAreTheToolbarsOwnElements() throws {
        // Arrange
        let window = ShellWindow(size: NSSize(width: 1_440, height: 900))
        window.isReleasedWhenClosed = false
        let toolbar = MainToolbar()
        window.toolbar = toolbar.toolbar
        toolbar.window = window
        let frame = try #require(Self.frameView(of: window))
        func settle() {
            window.layoutIfNeeded()
            frame.layoutSubtreeIfNeeded()
            frame.displayIfNeeded()
        }
        func viewers() -> [NSView] {
            Self.views(under: frame).filter { NSStringFromClass(type(of: $0)).contains("NSToolbarItemViewer") }
        }
        func toolbarElements() -> [any NSAccessibilityProtocol] {
            Self.views(under: frame).filter { NSStringFromClass(type(of: $0)) == "NSToolbarView" }.flatMap { Self.elements(under: $0) }
        }

        // Act
        settle()
        let first = viewers()
        let report = AccessibilityAudit.audit(frame)
        let toolbarFindings = report.findings.filter { finding in finding.path.contains { $0.hasPrefix("NSToolbar") } }
        let labels = toolbarElements().compactMap { $0.accessibilityLabel() }
        toolbar.apply(.hidden)
        toolbar.apply(.shown)
        settle()
        let rebuilt = viewers()
        let rebuiltFindings = AccessibilityAudit.audit(frame).findings.filter { finding in finding.path.contains { $0.hasPrefix("NSToolbar") } }

        // Assert
        #expect(window.isVisible == false)
        #expect(first.count == 1 && rebuilt.count == 1)
        #expect(first.allSatisfy { !$0.isAccessibilityElement() })
        #expect(rebuilt.allSatisfy { !$0.isAccessibilityElement() })
        #expect(toolbarFindings.isEmpty, "\(toolbarFindings)")
        #expect(rebuiltFindings.isEmpty, "\(rebuiltFindings)")
        #expect(Set(labels).isSuperset(of: ["Back", "Forward", "Search"]), "\(labels)")
    }

    /// The docked call bar for a call with Alice Chen at 1:02 is a group VoiceOver reads as "Call with Alice Chen, 1:02";
    /// inside it Show Call Window reads "Show Call Window", the tooltip it shows, so the symbol-only button's tooltip
    /// starts with its label (3.32.3) and the audit of the bar finds nothing. The group's label follows the duration,
    /// and a leaving bar leaves VoiceOver with its controls.
    @Test func dockedCallBarNamesTheCallAndShowCallWindowItsAction() throws {
        // Arrange
        let bar = CallCapsuleView(name: UserText("Alice Chen"), face: .person("@alice:example.org"), duration: "1:02") { _ in }
        bar.frame = CGRect(x: 0, y: 0, width: 1_440, height: CallCapsuleView.height)
        bar.layoutSubtreeIfNeeded()
        let button = bar.showWindowButton

        // Act
        let report = AccessibilityAudit.audit(bar)
        let groupLabel = AccessibilityAudit.normalised(bar.accessibilityLabel() ?? "")
        let buttonLabel = button.cell?.accessibilityLabel()
        bar.show(name: UserText("Alice Chen"), face: .person("@alice:example.org"), duration: "1:03")
        let ticked = AccessibilityAudit.normalised(bar.accessibilityLabel() ?? "")
        let tickedButton = button.cell?.accessibilityLabel()
        bar.leave()

        // Assert
        #expect(report.findings.isEmpty, "\(report.findings)")
        #expect(bar.accessibilityRole() == .group)
        #expect(groupLabel == "Call with Alice Chen, 1:02")
        #expect(buttonLabel == "Show Call Window" && button.accessibilityLabel() == "Show Call Window")
        #expect(button.toolTip == "Show Call Window")
        #expect(ticked == "Call with Alice Chen, 1:03" && tickedButton == "Show Call Window")
        #expect(report.elements.contains { $0.label == "Show Call Window" && $0.role == .button })
        #expect(bar.isAccessibilityElement() == false)
    }

    /// An invite's header (no title button: plain kind and name, the Messages tab only) reads its name as the
    /// conversation's heading (3.32.4): exactly one element of the heading role, named "Free Crypto", and the audit
    /// finds no element without a role. A joined room's header reads the name through its title button, inside one
    /// heading named for the conversation (no second heading in the plain name's place), and a header that shows the
    /// invite after the room reads it as the invite's.
    @Test func plainHeaderTitleIsTheConversationsHeading() throws {
        // Arrange
        let invite = ConversationHeaderContent(
            name: "Free Crypto", kind: .publicRoom, star: .absent, notEncrypted: true, topic: "Prices and more", members: nil, alerts: .alerting,
            tabs: .messagesOnly, conversation: "!invite", details: .none, find: false)
        let room = ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .off, notEncrypted: false, topic: "Weekly critique", members: nil, alerts: .alerting,
            tabs: .all, conversation: "!room", encrypted: true)
        func header(showing content: ConversationHeaderContent) -> ConversationHeaderView {
            let header = ConversationHeaderView()
            header.frame = CGRect(x: 0, y: 0, width: 1_000, height: ConversationHeaderView.height)
            header.show(content)
            header.layoutSubtreeIfNeeded()
            return header
        }
        let invited = header(showing: invite)
        let joined = header(showing: room)
        let switched = header(showing: room)

        // Act
        switched.show(invite)
        switched.layoutSubtreeIfNeeded()
        let headings = { (header: ConversationHeaderView) in
            Self.elements(under: header).filter { $0.accessibilityRole() == .headingRole }.map { $0.accessibilityLabel() ?? "" }
        }
        let roleless = { (header: ConversationHeaderView) in
            AccessibilityAudit.audit(header).findings.filter { finding in
                if case .unknownRole = finding { return true }
                if case .missingRole = finding { return true }
                return false
            }
        }

        // Assert
        #expect(headings(invited) == ["Free Crypto"])
        #expect(roleless(invited).isEmpty, "\(roleless(invited))")
        #expect(headings(joined) == ["design-review"])
        #expect(roleless(joined).isEmpty, "\(roleless(joined))")
        #expect(joined.titleButton.cell?.accessibilityLabel() == "design-review, Private room, Encrypted")
        #expect(joined.titleButton.cell?.accessibilityHelp() == "Conversation Details")
        #expect(headings(switched) == ["Free Crypto"])
        #expect(roleless(switched).isEmpty, "\(roleless(switched))")
    }
}
