package import AppKit
internal import FabricStrings

/// The sidebar's search field (DESIGN.md 3.6, CR-W14-5's `FocusOwner.searchField`): an `NSSearchField` capsule at the
/// system's extra-large size in a top-aligned accessory of the sidebar item, inset 8 pt, with the soft scroll edge, so
/// the list scrolls beneath it (P4). ⌘F makes it first responder inside the shortcut's handler. What typing in it shows
/// (suggestions, results) is W14.4's.
///
/// ```swift
/// let search = SidebarSearchAccessory()
/// split.sidebarItem.addTopAlignedAccessoryViewController(search)
/// focus.register(search.field, as: .searchField, in: window)
/// ```
package final class SidebarSearchAccessory: NSSplitViewItemAccessoryViewController {
    /// The field.
    package let field = NSSearchField()

    /// The accessory's height: the field and its insets.
    package static let height = FabricMetric[.searchFieldHeight] + 2 * FabricMetric[.sidebarInset]

    /// An accessory holding an empty field with the placeholder "Search".
    package init() {
        super.init(nibName: nil, bundle: nil)
        automaticallyAppliesContentInsets = false
        if #available(macOS 26.1, *) {
            preferredScrollEdgeEffectStyle = .soft
        }
    }

    /// Accessories are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The field inside its insets.
    override package func loadView() {
        let inset = FabricMetric[.sidebarInset]
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: Self.height))
        field.controlSize = .extraLarge
        field.borderShape = .capsule
        field.placeholderString = L10n.sidebarSearchPlaceholder()
        field.setAccessibilityLabel(L10n.sidebarSearchPlaceholder())
        field.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
            field.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
            field.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            container.heightAnchor.constraint(equalToConstant: Self.height),
        ])
        view = container
    }

    /// The placeholder for `text` (a scope such as "Search in Design Review", or the account's with several).
    package func setPlaceholder(_ text: String) {
        field.placeholderString = text
        field.setAccessibilityLabel(text)
    }
}
