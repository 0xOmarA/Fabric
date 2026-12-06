package import AppKit
internal import FabricComponents
internal import FabricStrings
internal import SwiftUI

/// Slack's Keyboard Shortcuts pane in the right card, under the card's own title: the focused search field, the rule
/// under it, and the list the field narrows.
///
/// ```swift
/// inspect(.shortcuts, controller: ShortcutPanelController())
/// ```
package final class ShortcutPanelController: NSViewController, NSSearchFieldDelegate {
    /// Slack's field placement under the pane's title.
    package enum Metrics {
        /// The field's top, from the top of the card's body.
        static let fieldTop: CGFloat = -2
        /// The field's leading inset.
        static let fieldLeading: CGFloat = 16
        /// The field's trailing inset.
        static let fieldTrailing: CGFloat = 12
        /// The field's height.
        static let fieldHeight: CGFloat = 36
        /// Space between the field and the rule under it.
        static let ruleGap: CGFloat = 12
    }

    /// The search field.
    package let field = DetailsFindField()
    /// What the field holds, which the list follows.
    private let query = ShortcutPanelQuery()
    /// The rule under the field.
    private let rule = FormSurfaceView(fill: .shortcutRule, edge: nil, radius: 0)
    /// The list.
    private lazy var list = NSHostingView(rootView: ShortcutHelpView(query: query))

    /// An empty search over every shortcut.
    package init() {
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The field, its rule and the list.
    override package func loadView() {
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 364, height: 600))
        field.identifier = NSUserInterfaceItemIdentifier("fabric.shortcuts.search")
        field.placeholderString = L10n.shortcutsPanelSearch()
        field.setVoiceOverLabel(L10n.shortcutsPanelSearch())
        field.delegate = self
        list.setAccessibilityIdentifier("fabric.shortcuts.list")
        container.addSubview(list)
        container.addSubview(rule)
        container.addSubview(field)
        view = container
    }

    /// The field takes the keyboard as the pane opens, as Slack's does.
    override package func viewDidAppear() {
        super.viewDidAppear()
        FormKit.window(of: field)?.makeFirstResponder(field)
    }

    /// Lays the field, rule and list out from the top.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let fieldTop = bounds.maxY - Metrics.fieldTop
        field.frame = CGRect(
            x: Metrics.fieldLeading, y: fieldTop - Metrics.fieldHeight,
            width: max(bounds.width - Metrics.fieldLeading - Metrics.fieldTrailing, 0), height: Metrics.fieldHeight)
        let ruleY = field.frame.minY - Metrics.ruleGap - ShortcutHelpView.Metrics.rule
        rule.frame = CGRect(x: 0, y: ruleY, width: bounds.width, height: ShortcutHelpView.Metrics.rule)
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(ruleY, 0))
    }

    /// The list follows each change of the field.
    package func controlTextDidChange(_ notification: Notification) {
        query.text = field.stringValue
    }

    /// The words the list is narrowed to.
    package var searchText: String {
        query.text
    }
}
