package import AppKit

/// Ask to Join's popover on a directory or space browser row (DESIGN.md 3.16.2, [C66]): 300 pt wide, [C60]'s request
/// field (placeholder "Add a message (optional)", two lines) and Send Request, a 28 pt button in `primaryGreen`. Return
/// sends and Escape closes it; nothing is sent until Send Request.
///
/// ```swift
/// let ask = AskToJoinPopoverController { message in model.knock(room, message: message) }
/// FormPopovers.show(ask, from: button)
/// ```
package final class AskToJoinPopoverController: NSViewController {
    /// Sends the request with the typed message.
    private let send: (String) -> Void
    /// The request field.
    package let messageBox = FormTextBox(placeholder: FormsCopy.requestPlaceholder, lines: 2)
    /// Closes the popover.
    package var dismiss: (() -> Void)?

    /// A popover that hands its message to `send`.
    package init(send: @escaping (String) -> Void) {
        self.send = send
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The field over Send Request, 16 pt in from the popover's edges.
    override package func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        let button = FormKit.button(FormsCopy.sendRequest, style: .green)
        button.target = self
        button.action = #selector(sendPressed)
        button.keyEquivalent = "\r"
        messageBox.onReturn = { [weak self] in self?.sendRequest() }
        for view in [messageBox, button] as [NSView] {
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 300),
            messageBox.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            messageBox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            messageBox.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            button.topAnchor.constraint(equalTo: messageBox.bottomAnchor, constant: 12),
            button.trailingAnchor.constraint(equalTo: messageBox.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
    }

    /// Sends the request with the field's text and closes the popover.
    package func sendRequest() {
        send(messageBox.text)
        dismiss?()
    }

    /// Send Request was pressed.
    @objc private func sendPressed() {
        sendRequest()
    }

    /// Escape closes the popover, sending nothing.
    override package func cancelOperation(_ sender: Any?) {
        dismiss?()
    }
}

/// Shows a form's popover ([C66]) under the control that opened it: a transient `NSPopover`, which Escape and a click
/// outside close.
@MainActor
package enum FormPopovers {
    /// Shows `content` in a popover whose arrow points at `anchor`; the content's `dismiss` closes it.
    package static func show(_ content: AskToJoinPopoverController, from anchor: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = content
        content.dismiss = { [weak popover] in popover?.performClose(nil) }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }
}
