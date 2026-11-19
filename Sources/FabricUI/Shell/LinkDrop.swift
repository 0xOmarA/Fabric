package import AppKit
package import FabricPresentation

/// A link to a message, a conversation or a person dropped on the main window (the owner's request of 2026-11-17):
/// wherever no view inside takes the drag (the rail, the list, the transcript, the right card), the window's root view
/// (`FieldView.linkDrop`) offers Copy for a drag whose URL or text reads as such a link (`PastedLink`), and the drop
/// opens it as Open Link… does. A drag of anything else, of text longer than any link (refused before it is read), or
/// over a sheet or an in-window modal is not taken: the pointer shows no Copy and nothing changes. The message box keeps
/// drags of text (it inserts them) and the conversation card drags of files, since AppKit hands a drag to the deepest
/// view registered for its types. Only the drag's own pasteboard is read, never the general pasteboard.
///
/// ```swift
/// field.linkDrop = LinkDrop(refuses: { window.isUnderSheet }) { link in controller.openPastedLink(link.link) }
/// ```
@MainActor
package final class LinkDrop {
    /// The pasteboard types a dropped link comes in: a URL (dragged from a browser's address field or a link), or text.
    package static let draggedTypes: [NSPasteboard.PasteboardType] = [.URL, .string]
    /// Whether the window takes no drop now (a sheet is up on it).
    private let refuses: @MainActor () -> Bool
    /// Opens a dropped link.
    private let opens: @MainActor (PastedLink) -> Void
    /// The link the drag under way carries, read once per drag (by its sequence number).
    private var carried: (sequence: Int, link: PastedLink?)?

    /// A drop that opens each dropped link with `opens`, unless `refuses` answers true.
    package init(refuses: @escaping @MainActor () -> Bool, opens: @escaping @MainActor (PastedLink) -> Void) {
        self.refuses = refuses
        self.opens = opens
    }

    /// The operation the pointer shows for `drag`: Copy for a link the window can take now, none otherwise.
    package func operation(for drag: any NSDraggingInfo) -> NSDragOperation {
        !refuses() && link(of: drag) != nil ? .copy : []
    }

    /// The drop: its link opens, or nothing happens.
    package func drop(_ drag: any NSDraggingInfo) -> Bool {
        guard !refuses(), let link = link(of: drag) else {
            carried = nil
            return false
        }
        carried = nil
        opens(link)
        return true
    }

    /// Forgets the drag.
    package func end() {
        carried = nil
    }

    /// The link `drag` carries, read from its pasteboard once per drag.
    private func link(of drag: any NSDraggingInfo) -> PastedLink? {
        if let carried, carried.sequence == drag.draggingSequenceNumber {
            return carried.link
        }
        let read = Self.link(on: drag.draggingPasteboard)
        carried = (drag.draggingSequenceNumber, read)
        return read
    }

    /// The link on a drag's pasteboard: its URL, else its text, read as a link; nil for anything else.
    package static func link(on pasteboard: NSPasteboard) -> PastedLink? {
        guard let text = pasteboard.string(forType: .URL) ?? pasteboard.string(forType: .string) else {
            return nil
        }
        return PastedLink(text)
    }
}
