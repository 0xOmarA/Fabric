package import AppKit
internal import FabricPresentation
internal import FabricStrings

/// A conversation card that takes files dragged onto it (Slack's drag to upload): files from Finder, or an image dragged
/// from another application, become attachment chips in the card's message box exactly as Add › Files… makes them, with
/// the same chips, limits and refusals (`ComposerController.attach(_:)`). While a drag that carries files is over the
/// card, Slack's drop highlight covers it ([`ConversationDropHighlight`]) and says where the files go, or why they
/// can't go there: a conversation where the account can't send (the composer is replaced by its standing bar, or the
/// room's rules refuse `m.room.message`) refuses the drop, and a guest is shown the same "needs a full account" sheet as
/// Add › Files… gives.
///
/// The card's whole view is the drop target, so a drop anywhere on the transcript or on the message box lands in the same
/// place: AppKit hands a drag to the deepest view registered for its types and then its superviews, and the message box's
/// text view passes drags of files to the card (`ComposerTextView`'s drag overrides), keeping only drags of text.
///
/// ```swift
/// let body = ConversationDropView()
/// body.dropSurface = composerSurface
/// ```
package class ConversationDropView: NSView {
    /// Whether a host can transfer focus here while replacing its focused editor.
    package var acceptsContentFocus = false

    /// The pane can accept a direct handoff when its buttons are outside Keyboard Navigation.
    override package var acceptsFirstResponder: Bool {
        acceptsContentFocus || super.acceptsFirstResponder
    }

    /// The pane's own controls supply the Tab stops.
    override package var canBecomeKeyView: Bool {
        !acceptsContentFocus && super.canBecomeKeyView
    }

    /// The surface whose composer a drop goes to; its message box passes drags of files to this card.
    package weak var dropSurface: ComposerSurfaceView? {
        didSet {
            dropSurface?.dropCard = self
        }
    }
    /// Slack's highlight, shown while a drag that carries files is over the card.
    package let dropHighlight = ConversationDropHighlight()
    /// The attachments the drag under way carries, read once per drag (by its sequence number).
    private var carried: (sequence: Int, attachments: [ComposerAttachment])?

    /// The pasteboard types a drop can carry: files, and image data (PNG or TIFF) dragged from another application.
    package static let draggedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

    /// A card that takes dropped files once its surface is set.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        dropHighlight.isHidden = true
        dropHighlight.autoresizingMask = [.width, .height]
        registerForDraggedTypes(Self.draggedTypes)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    // MARK: NSDraggingDestination

    /// A drag came over the card.
    override package func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragMoved(sender)
    }

    /// A drag moved over the card: the highlight follows the conversation's state now.
    override package func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragMoved(sender)
    }

    /// The drag left the card.
    override package func draggingExited(_ sender: (any NSDraggingInfo)?) {
        endDrag()
    }

    /// The drag ended, dropped here or elsewhere.
    override package func draggingEnded(_ sender: any NSDraggingInfo) {
        endDrag()
    }

    /// A drop is taken only when the drag carries files or an image.
    override package func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !attachments(of: sender).isEmpty
    }

    /// The drop: its files become chips, or the refusal stands.
    override package func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let dropped = attachments(of: sender)
        endDrag()
        guard !dropped.isEmpty, let surface = dropSurface else {
            return false
        }
        return surface.receiveDrop(dropped)
    }

    // MARK: Drag state

    /// Shows the highlight for what a drop now would do, and answers the operation the pointer shows: Copy where the
    /// files would become chips (or where a guest is told why not, as Add › Files… tells them), none where the account
    /// can't send.
    private func dragMoved(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let surface = dropSurface, !attachments(of: sender).isEmpty else {
            dropHighlight.isHidden = true
            return []
        }
        let acceptance = surface.dropAcceptance
        guard let content = ConversationDropHighlight.Content(acceptance, subject: surface.subject) else {
            dropHighlight.isHidden = true
            return []
        }
        showHighlight(content)
        switch acceptance {
        case .attaches, .refused(.needsFullAccount): return .copy
        case .refused(.cannotSend), .unavailable: return []
        }
    }

    /// Shows `content` over everything the card draws.
    private func showHighlight(_ content: ConversationDropHighlight.Content) {
        dropHighlight.show(content)
        dropHighlight.frame = bounds
        if subviews.last !== dropHighlight {
            addSubview(dropHighlight, positioned: .above, relativeTo: nil)
        }
        dropHighlight.isHidden = false
    }

    /// Hides the highlight and forgets the drag.
    private func endDrag() {
        dropHighlight.isHidden = true
        carried = nil
    }

    /// The attachments `drag` carries, read from its pasteboard once per drag.
    private func attachments(of drag: any NSDraggingInfo) -> [ComposerAttachment] {
        if let carried, carried.sequence == drag.draggingSequenceNumber {
            return carried.attachments
        }
        let read = ComposerPasteboard.dropped(on: drag.draggingPasteboard)
        carried = (drag.draggingSequenceNumber, read)
        return read
    }
}

/// What a drop of files on a conversation would do now.
nonisolated package enum ComposerDropAcceptance: Sendable, Equatable {
    /// The files become chips in the message box.
    case attaches
    /// The drop is refused, for this reason.
    case refused(ComposerDropRefusal)
    /// The card shows no conversation to drop into: the drag is not taken and nothing is shown.
    case unavailable
}

/// Why a drop of files is refused.
nonisolated package enum ComposerDropRefusal: Sendable, Equatable {
    /// The account can't send in the conversation: its composer is replaced by the standing bar (an invite, a left room,
    /// a refused request), or the room's rules refuse `m.room.message`.
    case cannotSend
    /// The account is a guest, which can't upload (ES 1.4.7): the "needs a full account" sheet explains, as for Add ›
    /// Files….
    case needsFullAccount
}

extension ComposerSurfaceView {
    /// What a drop of files would do now: not taken while a sheet covers the window (the person can neither see nor act on
    /// the message box under it, so no highlight and no chip), refused where a bar replaces the composer or the room
    /// refuses messages, refused with the guest sheet for an account that may not upload, otherwise chips.
    package var dropAcceptance: ComposerDropAcceptance {
        guard let composer, FormKit.window(of: self)?.attachedSheet == nil else {
            return .unavailable
        }
        if replacement != nil || composer.model.roomRefuses(.message) {
            return .refused(.cannotSend)
        }
        guard composer.mayAttach else {
            return .refused(.needsFullAccount)
        }
        return .attaches
    }

    /// Takes `dropped` as Add › Files… takes chosen files: chips in the message box, which then has the focus; a guest
    /// gets the explanation sheet. Returns whether the drop was taken.
    package func receiveDrop(_ dropped: [ComposerAttachment]) -> Bool {
        guard let composer else {
            return false
        }
        switch dropAcceptance {
        case .attaches:
            composer.attach(dropped)
            composer.window?.makeFirstResponder(composer.textView)
            return true
        case .refused(.needsFullAccount):
            composer.refuseAttachment()
            return false
        case .refused(.cannotSend), .unavailable:
            return false
        }
    }
}

extension ComposerPasteboard {
    /// The attachments a drag carries: its files (folders left out, as Files… can't choose them), else one image's data
    /// (PNG preferred); none for a drag of text alone.
    package static func dropped(on pasteboard: NSPasteboard) -> [ComposerAttachment] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let files = urls.filter { !isFolder($0) }
        if !files.isEmpty {
            return files.map(ComposerAttachment.file)
        }
        guard urls.isEmpty, let image = image(on: pasteboard, types: pasteboard.types ?? []) else {
            return []
        }
        return [image]
    }

    /// Whether `url` names a folder.
    private static func isFolder(_ url: URL) -> Bool {
        url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}
