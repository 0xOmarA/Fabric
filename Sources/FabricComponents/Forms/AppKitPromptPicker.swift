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
    /// The menu items before the first choice: one when the picker starts with nothing chosen.
    private let leading: Int

    /// Builds a native menu from the supplied options and a label styled for the prompt. With `placeholder`, the menu
    /// starts on that line, which is no choice and leaves the menu once the user picks one.
    package init(
        _ choices: [AppKitPromptChoice], selected: Int? = nil, placeholder: String? = nil, label: String, font: NSFont, caption: NSTextField? = nil
    ) {
        self.choices = choices
        self.caption = caption
        leading = placeholder == nil ? 0 : 1
        popUp = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), pullsDown: false)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = Self.captionGap
        translatesAutoresizingMaskIntoConstraints = false
        popUp.translatesAutoresizingMaskIntoConstraints = false
        popUp.font = font
        popUp.setAccessibilityLabel(label)
        if let placeholder {
            // Enabled, so the pop-up's title reads in its normal ink and the control the person must use first does not
            // look disabled (N28M-7); it leaves the menu once a choice is made (`selectionChanged`), so it cannot be
            // picked again.
            popUp.autoenablesItems = false
            popUp.menu?.addItem(NSMenuItem(title: placeholder, action: nil, keyEquivalent: ""))
        }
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
            popUp.selectItem(at: selected + leading)
        }
        selectionChanged()
    }

    /// A prompt constructs its picker from current choices.
    package required init?(coder: NSCoder) { nil }

    /// The selected option's index, used only with the same displayed choices; -1 while the placeholder shows.
    package var selectedIndex: Int { popUp.indexOfSelectedItem - leading }

    /// Reports the complete distinguishing value beside the current choice.
    @objc private func selectionChanged() {
        let index = selectedIndex
        if leading == 1, index >= 0 {
            popUp.item(at: 0)?.isHidden = true
        }
        let identity = choices.indices.contains(index) ? choices[index].identity : nil
        caption?.stringValue = identity ?? ""
        caption?.isHidden = identity == nil
        popUp.toolTip = identity
        onSelection?(index)
    }
}
