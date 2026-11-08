package import AppKit

/// The main window's three columns (DESIGN.md 3.3, ES 1.8.2 as CR-W14-1 changes it): the sidebar edge to edge [D1], the
/// conversation, and the details panel as an inspector column that resizes the conversation [D7].
///
/// The sidebar snaps to its narrow width when a divider drag ends below `sidebarWidthMinimum` [S4]: the override of
/// `splitView(_:constrainSplitPosition:ofSubviewAt:)` moves any proposed position under 220 pt to 96 pt. NSSplitViewController
/// has no implementation of that method at run time (P6, 4.2), so the override never calls `super`.
///
/// ```swift
/// let split = MainSplitViewController(sidebar: sidebar, content: pane, inspector: details)
/// split.showInspector(true)          // the conversation narrows by 300 pt; a narrow window collapses the sidebar
/// ```
package final class MainSplitViewController: NSSplitViewController {
    /// The sidebar's item.
    package let sidebarItem: NSSplitViewItem
    /// The conversation's item.
    package let contentItem: NSSplitViewItem
    /// The details panel's item, collapsed until Details opens.
    package let inspectorItem: NSSplitViewItem
    /// Counts of the snap, for checks.
    package private(set) var snaps = 0

    /// The sidebar's width when the window first shows.
    package static let sidebarWidth = FabricMetric[.sidebarWidth]
    /// The sidebar's narrow width, where it shows avatars only [S4].
    package static let narrowWidth = FabricMetric[.sidebarWidthNarrow]
    /// Below this width a drag snaps the sidebar to `narrowWidth`.
    package static let snapThreshold = FabricMetric[.sidebarWidthMinimum]
    /// The widest the sidebar can be dragged.
    package static let sidebarMaximum = FabricMetric[.sidebarWidthMaximum]
    /// The narrowest the conversation can be.
    package static let contentMinimum: CGFloat = 400
    /// The details panel's width.
    package static let inspectorWidth = FabricMetric[.inspectorWidth]

    /// Columns over `sidebar`, `content` and `inspector`.
    package init(sidebar: NSViewController, content: NSViewController, inspector: NSViewController) {
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        contentItem = NSSplitViewItem(viewController: content)
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        super.init(nibName: nil, bundle: nil)
        sidebarItem.minimumThickness = Self.narrowWidth
        sidebarItem.maximumThickness = Self.sidebarMaximum
        sidebarItem.preferredThicknessFraction = NSSplitViewItem.unspecifiedDimension
        sidebarItem.canCollapseFromWindowResize = true
        sidebarItem.titlebarSeparatorStyle = .none
        contentItem.automaticallyAdjustsSafeAreaInsets = false
        contentItem.minimumThickness = Self.contentMinimum
        contentItem.titlebarSeparatorStyle = .none
        inspectorItem.minimumThickness = Self.inspectorWidth
        inspectorItem.maximumThickness = Self.inspectorWidth
        inspectorItem.titlebarSeparatorStyle = .none
        addSplitViewItem(sidebarItem)
        addSplitViewItem(contentItem)
        addSplitViewItem(inspectorItem)
        inspectorItem.isCollapsed = true
        splitView.dividerStyle = .thin
        splitView.autosaveName = "FabricMainSplit"
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The narrow-sidebar snap: a sidebar divider position under 220 pt becomes 96 pt; every other position is the
    /// one proposed (the items' own thickness limits apply after this).
    override package func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex == 0, !sidebarItem.isCollapsed else {
            return proposedPosition
        }
        guard proposedPosition < Self.snapThreshold else {
            return proposedPosition
        }
        snaps += 1
        return Self.narrowWidth
    }

    /// Opens or closes the details panel. Opening it in a window too narrow for the sidebar, the conversation's 400 pt
    /// and the panel collapses the sidebar first (3.3, narrow window), so Show Sidebar appears in the toolbar.
    package func showInspector(_ shown: Bool) {
        guard shown else {
            inspectorItem.isCollapsed = true
            return
        }
        let total = splitView.bounds.width
        let sidebar = sidebarItem.isCollapsed ? 0 : sidebarItem.viewController.view.frame.width
        if !sidebarItem.isCollapsed, total - sidebar - Self.inspectorWidth < Self.contentMinimum {
            sidebarItem.isCollapsed = true
        }
        inspectorItem.isCollapsed = false
        splitView.layoutSubtreeIfNeeded()
        setInspectorDivider()
    }

    /// Whether the details panel is open.
    package var isInspectorShown: Bool {
        !inspectorItem.isCollapsed
    }

    /// Sets the divider before the panel from the window's laid-out width, so the panel is exactly 300 pt (the thin
    /// divider takes no width, P3).
    private func setInspectorDivider() {
        let index = splitViewItems.count - 2
        guard index >= 0 else {
            return
        }
        splitView.setPosition(splitView.bounds.width - Self.inspectorWidth, ofDividerAt: index)
    }
}
