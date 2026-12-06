public import AppKit

/// The measured surface and native scrolling of the Settings navigation rail.
open class AppKitSettingsNavigationTable: NSTableView {
    /// The rail's width beside the growing Settings form.
    nonisolated package static let railWidth: CGFloat = 221
    /// The space before the first row, whose plate adds its own vertical inset.
    nonisolated package static let topInset: CGFloat = 14
    /// Keeps the final row from touching the bottom edge when scrolled to the end.
    private static let bottomInset: CGFloat = 8
    /// Initial size used until the window sets the split's bounds.
    private static let initialHeight: CGFloat = 400

    /// The rail has one resizable column on the opaque surface of the enclosing Settings form.
    override public init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pane"))
        column.resizingMask = .autoresizingMask
        column.width = Self.railWidth
        addTableColumn(column)
        headerView = nil
        style = .plain
        backgroundColor = .clear
        intercellSpacing = .zero
        gridStyleMask = []
        selectionHighlightStyle = .none
        allowsEmptySelection = true
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        focusRingType = .none
    }

    /// The Settings navigation rail is built in code.
    public required init?(coder: NSCoder) { nil }

    /// Installs the table beneath an overlay scroller. A controller still owns the table's actions and data source.
    package func makeScrollView() -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.railWidth, height: Self.initialHeight))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        SlackScroller.install(in: scroll)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: Self.topInset, left: 0, bottom: Self.bottomInset, right: 0)
        scroll.documentView = self
        return scroll
    }
}

/// How one native navigation row is read.
nonisolated package enum SettingsNavigationReading: Equatable {
    /// A selectable account or category.
    case choice
    /// A separate command such as Add Account.
    case command
    /// A note or notice with possible accessible nested controls.
    case text
    /// A native cell that has not been configured.
    case none
}

/// Supplies a navigation cell's intent and selection without exposing the AppKit row view to assistive clients.
@MainActor
package protocol SettingsNavigationReadingDelegate: AnyObject {
    /// Native selection, used by the table's accessibility contract.
    var isSelected: Bool { get }
    /// The row's combined accessible name.
    var spoken: String { get }
    /// Whether this row is selectable, a command or a text notice.
    var reading: SettingsNavigationReading { get }
    /// The table processes the row's press.
    func press() -> Bool
}

/// One transparent accessibility element inside a Settings table cell. It routes pointer input to the cell below it.
package final class SettingsNavigationElement: NSView {
    /// The row supplies its semantics after being mounted by the table.
    package weak var row: (any SettingsNavigationReadingDelegate)?
    /// Any independently actionable controls, such as a notice's Dismiss button.
    package var controls: [Any] = []

    /// The table cell supplies the element's bounds.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
    }

    /// Navigation elements are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Matches the top-left coordinates of a navigation cell.
    override package var isFlipped: Bool { true }

    /// A pointer reaches the native controls or the table itself.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// An empty table cell contributes no extra item.
    override package func isAccessibilityElement() -> Bool { (row?.reading ?? .none) != .none }

    /// The row announces its choice, command or notice semantics.
    override package func accessibilityRole() -> NSAccessibility.Role? {
        switch row?.reading ?? .none {
        case .choice: .cell
        case .command: .button
        case .text: .staticText
        case .none: nil
        }
    }

    /// The table supplies all spoken identity, including any badge value.
    override package func accessibilityLabel() -> String? { row?.spoken }

    /// Only account and category choices can be selected.
    override package func isAccessibilitySelected() -> Bool { row?.reading == .choice && row?.isSelected == true }

    /// Choosing via accessibility activates the same native selection.
    override package func setAccessibilitySelected(_ accessibilitySelected: Bool) {
        if accessibilitySelected, row?.isSelected == false {
            _ = row?.press()
        }
    }

    /// Passes a press to the current row.
    override package func accessibilityPerformPress() -> Bool { row?.press() ?? false }

    /// AppKit exposes a notice's native action within the row itself.
    override package func accessibilityChildren() -> [Any]? { controls }
}
