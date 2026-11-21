package import AppKit

/// A search category's visible name and localized count, including its loading or bounded form.
nonisolated package struct SearchCategoryChoice: Equatable {
    /// The category in the closed menu.
    package let name: String
    /// The localized category and count displayed inside the menu.
    package let menuTitle: String

    /// A category and the count supplied by the caller.
    package init(name: String, menuTitle: String) {
        self.name = name
        self.menuTitle = menuTitle
    }
}

/// One results category menu, with a native control and counts for all choices (DESIGN 3.6.8.3, S16).
package final class SearchCategoryPicker: NSPopUpButton {
    /// The measured filter-row height.
    package static let rowHeight: CGFloat = 28
    /// The category label's system font size.
    private static let labelSize: CGFloat = 13
    /// The title and symbol visible before the menu opens.
    private let face = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// The category names and counts last projected by the page.
    private var choices: [SearchCategoryChoice] = []
    /// The checked menu row and closed face's category.
    private var selection: Int?
    /// Receives the chosen index in the caller's category order.
    package var chosen: (Int) -> Void = { _ in }

    /// A native pull-down anchored to the filter row.
    package init(accessibilityName: String) {
        super.init(frame: .zero, pullsDown: true)
        font = .systemFont(ofSize: Self.labelSize, weight: .semibold)
        let popUpCell = cell as? NSPopUpButtonCell
        popUpCell?.preferredEdge = .minY
        cell?.setAccessibilityLabel(accessibilityName)
        menu?.autoenablesItems = false
        menu?.addItem(face)
        face.isHidden = true
    }

    /// The search category menu is composed in code.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The measured native width fits the category name and its symbol.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width, height: Self.rowHeight)
    }

    /// The selectable items, after the native pull-down's hidden title item.
    private var categoryItems: [NSMenuItem] {
        itemArray.filter { $0 !== face }
    }

    /// Updates the existing menu and selected face when the query's counts or category change.
    package func show(_ choices: [SearchCategoryChoice], selected: Int, symbol: NSImage?) {
        guard choices.indices.contains(selected) else { return }
        if self.choices != choices {
            if self.choices.count != choices.count {
                for item in categoryItems {
                    menu?.removeItem(item)
                }
                for index in choices.indices {
                    let item = NSMenuItem(title: "", action: #selector(selectCategory(_:)), keyEquivalent: "")
                    item.tag = index
                    item.target = self
                    menu?.addItem(item)
                }
            }
            for (choice, item) in zip(choices, categoryItems) {
                item.title = choice.menuTitle
            }
            self.choices = choices
        }
        if selection != selected || face.title != choices[selected].name {
            selection = selected
            face.title = choices[selected].name
            face.image = symbol
            cell?.setAccessibilityValue(face.title)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
        for item in categoryItems {
            item.state = item.tag == selected ? .on : .off
        }
    }

    /// The current menu selection is sent back to the page's navigation model.
    @objc private func selectCategory(_ item: NSMenuItem) {
        chosen(item.tag)
    }

    /// The click that only brings the app forward leaves the search unchanged.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}
