import AppKit

/// A drag the test plays to a drop target: what `NSDraggingInfo` carries, on a pasteboard of its own (never the general
/// pasteboard, which is the user's), with no drag session and no image on screen.
@MainActor
final class ScriptedDrag: NSObject, NSDraggingInfo {
    /// The drag's pasteboard, unique to it.
    let draggingPasteboard = NSPasteboard.withUniqueName()
    /// The drag's sequence number.
    let draggingSequenceNumber: Int
    /// Where the pointer is, in window coordinates.
    var draggingLocation = NSPoint.zero
    /// The next drag's number.
    private static var sequence = 1_000

    /// A drag carrying `files`.
    convenience init(files: [URL]) {
        self.init()
        draggingPasteboard.writeObjects(files.map { $0 as NSURL })
    }

    /// A drag carrying image `data` of `type` alone, as an image dragged out of another application carries it.
    convenience init(image data: Data, type: NSPasteboard.PasteboardType) {
        self.init()
        draggingPasteboard.declareTypes([type], owner: nil)
        draggingPasteboard.setData(data, forType: type)
    }

    /// A drag carrying `text` alone.
    convenience init(text: String) {
        self.init()
        draggingPasteboard.declareTypes([.string], owner: nil)
        draggingPasteboard.setString(text, forType: .string)
    }

    /// An empty drag with the next sequence number.
    override init() {
        Self.sequence += 1
        draggingSequenceNumber = Self.sequence
        super.init()
    }

    /// Drops the pasteboard's contents.
    func release() {
        draggingPasteboard.releaseGlobally()
    }

    // MARK: NSDraggingInfo

    /// No window: the target is not on screen.
    var draggingDestinationWindow: NSWindow? { nil }
    /// A copy, as a drag from Finder offers.
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    /// The pointer.
    var draggedImageLocation: NSPoint { draggingLocation }
    /// No image.
    var draggedImage: NSImage? { nil }
    /// The view the drag started in; nil for another application's drag.
    var source: AnyObject?
    /// The view the drag started in, or nil: another application's drag.
    var draggingSource: Any? { source }
    /// The default formation.
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    /// No animation.
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    /// One item per file.
    var numberOfValidItemsForDrop: Int {
        get { draggingPasteboard.pasteboardItems?.count ?? 0 }
        set {}
    }
    /// No spring loading.
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    /// Nothing slides.
    func slideDraggedImage(to screenPoint: NSPoint) {}
    /// No items are enumerated.
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    /// Nothing to reset.
    func resetSpringLoading() {}
}
