package import AppKit
package import FabricComponents
internal import FabricStrings

/// The sidebar divider's keyboard stop: the kit's divider stop, named for the sidebar, whose Tab leaves it for the
/// neighbouring window region.
package final class SidebarResizeHandle: SplitDividerFocusStop {
    /// Tab leaves the divider for the neighbouring window region.
    package var onTab: (FocusDirection) -> KeyEquivalentAnswer = { _ in .notHandled }

    /// A stop named "Sidebar divider", visible whenever the list pane is drawn.
    package init() {
        super.init(label: L10n.shortcutSidebarDivider())
        keyHandler = { [weak self] event in
            guard let self, let direction = ShellWindow.tabDirection(of: event) else { return false }
            return self.onTab(direction) == .handled
        }
    }

    /// Views are built in code.
    package required init?(coder: NSCoder) {
        nil
    }
}
