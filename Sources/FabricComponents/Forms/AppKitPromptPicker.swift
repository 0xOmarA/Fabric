package import AppKit

/// The visible words of a native choice, with a separate distinguishing value where two titles otherwise look alike.
nonisolated package struct AppKitPromptChoice: Sendable, Equatable {
    /// The choice's ordinary title.
    package let title: String
    /// The complete identity retained in both the list and the selected caption.
    package let identity: String?

    /// A titled choice, optionally with a disambiguator.
    package init(title: String, identity: String? = nil) {
        self.title = title
        self.identity = identity
    }

    /// The native menu's item title.
    package var menuTitle: String {
        identity.map { "\(title) · \($0)" } ?? title
    }
}

/// A native pop-up for a C68 choice prompt, with a wrapping identity below its selected field when needed.
package final class AppKitPromptPicker: NSStackView {
    /// The unexpanded width of an ordinary prompt choice.
    private static let width: CGFloat = 260
    /// The native control's row height.
    private static let height: CGFloat = 26
    /// The gap from the choice to its full identity.
    private static let captionGap: CGFloat = 4

    /// The native menu and its current selection.
    package let popUp: NSPopUpButton
    /// A change made through the native menu, including keyboard and accessibility selection.
    package var onSelection: ((Int) -> Void)?
    /// The full text of the selected identity, when it distinguishes the choices.
    private let caption: NSTextField?
    /// Options in the application's order.
    private let choices: [AppKitPromptChoice]

    /// Builds a native menu from the supplied options and a label styled for the prompt.
    package init(_ choices: [AppKitPromptChoice], selected: Int? = nil, label: String, font: NSFont, caption: NSTextField? = nil) {
        self.choices = choices
        self.caption = caption
        popUp = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), pullsDown: false)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = Self.captionGap
        translatesAutoresizingMaskIntoConstraints = false
        popUp.translatesAutoresizingMaskIntoConstraints = false
        popUp.font = font
        popUp.setAccessibilityLabel(label)
        for choice in choices {
            popUp.menu?.addItem(NSMenuItem(title: choice.menuTitle, action: nil, keyEquivalent: ""))
        }
        popUp.target = self
        popUp.action = #selector(selectionChanged)
        addArrangedSubview(popUp)
        popUp.heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        if let caption, choices.contains(where: { $0.identity != nil }) {
            caption.lineBreakMode = .byCharWrapping
            addArrangedSubview(caption)
            popUp.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            caption.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        } else {
            popUp.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        }
        if let selected, choices.indices.contains(selected) {
            popUp.selectItem(at: selected)
        }
        selectionChanged()
    }

    /// A prompt constructs its picker from current choices.
    package required init?(coder: NSCoder) { nil }

    /// The selected option's index, used only with the same displayed choices.
    package var selectedIndex: Int { popUp.indexOfSelectedItem }

    /// Reports the complete distinguishing value beside the current choice.
    @objc private func selectionChanged() {
        let index = selectedIndex
        let identity = choices.indices.contains(index) ? choices[index].identity : nil
        caption?.stringValue = identity ?? ""
        caption?.isHidden = identity == nil
        popUp.toolTip = identity
        onSelection?(index)
    }
}
