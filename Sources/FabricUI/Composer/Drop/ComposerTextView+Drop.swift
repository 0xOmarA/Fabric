package import AppKit

/// Drops on the message box: a drag that carries files or an image goes to the conversation card around the box
/// (`ConversationDropView`), so a drop on the box attaches as a drop on the transcript does, under the same highlight; a
/// drag of text alone stays the text view's own and is inserted as the system inserts it. The surface showing the box
/// names the card (`dropCard`); a box outside a card (an edit in place) keeps every drag its own.
extension ComposerTextView {
    /// The card when `drag` carries files or an image and the box sits in a card that takes them.
    private func fileDropCard(for drag: any NSDraggingInfo) -> ConversationDropView? {
        guard let card = dropCard, !ComposerPasteboard.dropped(on: drag.draggingPasteboard).isEmpty else {
            return nil
        }
        return card
    }

    /// A drag of files is the card's; text is the box's.
    override package func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDropCard(for: sender)?.draggingEntered(sender) ?? super.draggingEntered(sender)
    }

    /// A drag of files is the card's; text is the box's.
    override package func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDropCard(for: sender)?.draggingUpdated(sender) ?? super.draggingUpdated(sender)
    }

    /// The card's highlight goes when the drag leaves the box.
    override package func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropCard?.draggingExited(sender)
        super.draggingExited(sender)
    }

    /// A drop of files is the card's; text is the box's.
    override package func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        fileDropCard(for: sender)?.prepareForDragOperation(sender) ?? super.prepareForDragOperation(sender)
    }

    /// A drop of files is the card's; text is the box's.
    override package func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        fileDropCard(for: sender)?.performDragOperation(sender) ?? super.performDragOperation(sender)
    }

    /// A drop of files is the card's; text is the box's.
    override package func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if let sender, fileDropCard(for: sender) != nil {
            return
        }
        super.concludeDragOperation(sender)
    }
}
