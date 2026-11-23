package import AppKit
internal import FabricComponents

/// Ask to Join's popover on a directory or space browser row (DESIGN.md 3.16.2, [C66]): 300 pt wide, [C60]'s request
/// field (placeholder "Add a message (optional)", two lines) and Send Request, the dialog's 36 pt button with 15 pt Bold
/// words in `primaryGreen`, as the same action in the Ask to Join sheet. It shows in Slack's popover card
/// (`CardPopover`: 8 pt corners, a 1 pt edge, the card's fill and shadow, no arrow). Return sends and Escape closes it;
/// nothing is sent until Send Request.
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
    /// Send Request, once the view is loaded.
    package private(set) var sendButton: FormButton?

    /// A popover that hands its message to `send`.
    package init(send: @escaping (String) -> Void) {
        self.send = send
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The field over Send Request, 16 pt in from the card's edges.
    override package func loadView() {
        let root = NSView()
        let button = FormKit.dialogButton(FormsCopy.sendRequest, style: .green)
        sendButton = button
        button.target = self
        button.action = #selector(sendPressed)
        button.keyEquivalent = "\r"
        messageBox.onReturn = { [weak self] in self?.sendRequest() }
        AppKitFormAccessoryRows.installRequest(in: root, field: messageBox, action: button)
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

/// Shows a form's popover ([C66]) under the control that opened it, in Slack's popover card (`CardPopover`), which
/// Escape and a click outside close.
@MainActor
package enum FormPopovers {
    /// Shows `content` in a card under `anchor`, leading edges aligned; the content's `dismiss` closes it.
    package static func show(_ content: AskToJoinPopoverController, from anchor: NSView) {
        let card = CardPopover(content: content)
        content.dismiss = { [weak card] in card?.close() }
        card.show(relativeTo: anchor.bounds, of: anchor, placement: .below)
    }
}
