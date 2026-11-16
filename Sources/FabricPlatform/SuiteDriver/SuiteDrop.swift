package import AppKit
internal import Foundation

/// The in-app driver's `drop` step (`axdrive --in-app <socket> drop <pid> <query> <x,y|middle> <file>...`): hands the
/// window a drop of files at a point the way AppKit hands a drag from Finder to its destination, with no drag session
/// and no pasteboard of the system's.
///
/// A real drop on a test copy needs a drag session started by another process, which moves the Mac's pointer and posts
/// events to the whole login session; neither is allowed while the owner works at this Mac. So the step finds the
/// destination as AppKit does for a drag over that point: the frontmost of the app's visible windows that holds the
/// point, the view the window's own hit test finds there (from the content view, as `first-click` reads it), and from
/// it up through its superviews the first view registered for a type the drag carries (`registerForDraggedTypes`).
/// It then calls that view's dragging-destination methods in AppKit's order with a stand-in for the dragging info
/// (`SuiteDraggingInfo`) whose pasteboard is a stand-in too (`SuiteDropPasteboard`): it holds only the files' URLs and
/// never reaches the pasteboard server.
///
/// What it does not reproduce, so a row cannot learn it from the step: whether AppKit offers the drag to the window at
/// all in a state the window server decides (a window under a sheet, a window of an inactive app behind another
/// app's), the spring-loading and periodic updates of a drag that rests, the drag image, and dragging items (a
/// destination that enumerates them gets none; the app's read the pasteboard).
///
/// The answer is one JSON line: the window, the destination's class (or none), each call made and what it returned.
@MainActor
package enum SuiteDrop {
    /// The drop of `files` at `point` (window coordinates) in `window`: the destination's answers, one JSON object.
    package static func drop(files: [URL], at point: NSPoint, in window: NSWindow, sequence: Int) -> [String: Any] {
        let pasteboard = SuiteDropPasteboard(files: files)
        let info = SuiteDraggingInfo(pasteboard: pasteboard, location: point, window: window, sequence: sequence)
        var line: [String: Any] = ["window": window.windowNumber, "point": [point.x, point.y], "files": files.count]
        guard let destination = destination(at: point, in: window, types: pasteboard.types ?? []) else {
            line["destination"] = NSNull()
            line["calls"] = [String]()
            return line
        }
        line["destination"] = String(describing: type(of: destination))
        var calls: [String] = []
        let entered = destination.draggingEntered(info)
        calls.append("draggingEntered=\(operations(entered))")
        let updated = destination.draggingUpdated(info)
        calls.append("draggingUpdated=\(operations(updated))")
        // A release over a destination that offers no operation is no drop: AppKit tells it the drag left.
        guard !updated.isEmpty else {
            destination.draggingExited(info)
            calls.append("draggingExited")
            destination.draggingEnded(info)
            calls.append("draggingEnded")
            line["calls"] = calls
            line["performed"] = false
            return line
        }
        let prepared = destination.prepareForDragOperation(info)
        calls.append("prepareForDragOperation=\(prepared)")
        var performed = false
        if prepared {
            performed = destination.performDragOperation(info)
            calls.append("performDragOperation=\(performed)")
            if performed {
                destination.concludeDragOperation(info)
                calls.append("concludeDragOperation")
            }
        }
        destination.draggingEnded(info)
        calls.append("draggingEnded")
        line["calls"] = calls
        line["performed"] = performed
        line["read"] = pasteboard.reads
        return line
    }

    /// The view AppKit would hand a drag carrying `types` at `point` (window coordinates) in `window`: from the view the
    /// window's hit test finds up through its superviews, the first one registered for one of the types; nil when none
    /// is.
    package static func destination(at point: NSPoint, in window: NSWindow, types: [NSPasteboard.PasteboardType]) -> NSView? {
        guard let content = window.contentView else {
            return nil
        }
        let local = content.convert(point, from: nil)
        let hit = content.subviews.reversed().lazy.compactMap { $0.hitTest(local) }.first ?? (content.bounds.contains(local) ? content : nil)
        guard let hit else {
            return nil
        }
        // The views from the content view down to the hit, found from the top (a view's superview is unowned(unsafe)).
        var path: [NSView] = []
        var current: NSView? = content
        while let view = current {
            path.append(view)
            current = view === hit ? nil : view.subviews.first { $0 === hit || hit.isDescendant(of: $0) }
        }
        let wanted = Set(types)
        return path.reversed().first { !Set($0.registeredDraggedTypes).isDisjoint(with: wanted) }
    }

    /// The names of the operations in `operation`, joined by "|", or "none".
    static func operations(_ operation: NSDragOperation) -> String {
        let named: [(NSDragOperation, String)] = [(.copy, "copy"), (.link, "link"), (.generic, "generic"), (.private, "private"), (.move, "move"), (.delete, "delete")]
        let names = named.filter { operation.contains($0.0) }.map(\.1)
        return names.isEmpty ? "none" : names.joined(separator: "|")
    }
}

/// The dragging info of a stand-in drag of files from Finder: its pasteboard holds the files, its source is another
/// application (nil, as a drag from another process reads), it offers copy, link, generic and move as Finder's does,
/// and it never shows an image.
@MainActor
package final class SuiteDraggingInfo: NSObject, NSDraggingInfo {
    /// The files' pasteboard.
    package let draggingPasteboard: NSPasteboard
    /// The point in the destination window's coordinates.
    package let draggingLocation: NSPoint
    /// The destination window.
    package let draggingDestinationWindow: NSWindow?
    /// The drag's number, one per step.
    package let draggingSequenceNumber: Int
    /// What a drag of files from Finder offers.
    package let draggingSourceOperationMask: NSDragOperation = [.copy, .link, .generic, .move]
    /// Where the image would be: the point.
    package var draggedImageLocation: NSPoint { draggingLocation }
    /// No image.
    package var draggedImage: NSImage? { nil }
    /// Another application's drag has no source in this process.
    package var draggingSource: Any? { nil }
    /// The formation of the items.
    package var draggingFormation: NSDraggingFormation = .default
    /// Whether the image would slide to the destination.
    package var animatesToDestination = false
    /// How many items the destination said it takes.
    package var numberOfValidItemsForDrop: Int
    /// No spring loading.
    package var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    /// A drag of `pasteboard`'s files at `location` in `window`, numbered `sequence`.
    package init(pasteboard: SuiteDropPasteboard, location: NSPoint, window: NSWindow, sequence: Int) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingDestinationWindow = window
        draggingSequenceNumber = sequence
        numberOfValidItemsForDrop = pasteboard.files.count
    }

    /// The image never slides.
    package func slideDraggedImage(to screenPoint: NSPoint) {}

    /// No file promises.
    package func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }

    /// No items are enumerated: a destination reads the files from the pasteboard, as the app's does.
    package func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    /// Nothing springs.
    package func resetSpringLoading() {}
}

/// The pasteboard of a stand-in drag: the files' URLs and nothing else, answered from memory. It never reaches the
/// pasteboard server: every read a drop destination makes is answered here, and nothing can be written.
package final class SuiteDropPasteboard: NSPasteboard {
    /// The dragged files.
    package let files: [URL]
    /// The reads the destination made, for the step's answer.
    private(set) var reads: [String] = []

    /// A pasteboard holding `files`.
    package init(files: [URL]) {
        self.files = files
        super.init()
    }

    /// File URLs, as a drag of files from Finder carries.
    override package var types: [NSPasteboard.PasteboardType]? {
        reads.append("types")
        return files.isEmpty ? [] : [.fileURL]
    }

    /// The files as URLs when `classArray` asks for them; nothing else.
    override package func readObjects(forClasses classArray: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]? = nil) -> [Any]? {
        reads.append("readObjects")
        guard classArray.contains(where: { $0 == NSURL.self }) else {
            return []
        }
        return files.map { $0 as NSURL }
    }

    /// Whether `classArray` can read the files.
    override package func canReadObject(forClasses classArray: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]? = nil) -> Bool {
        reads.append("canReadObject")
        return !files.isEmpty && classArray.contains { $0 == NSURL.self }
    }

    /// The first file's URL for the file URL type; nothing for any other.
    override package func data(forType dataType: NSPasteboard.PasteboardType) -> Data? {
        reads.append("data(\(dataType.rawValue))")
        guard dataType == .fileURL, let first = files.first else {
            return nil
        }
        return first.dataRepresentation
    }

    /// The first file's URL text for the file URL type; nothing for any other.
    override package func string(forType dataType: NSPasteboard.PasteboardType) -> String? {
        reads.append("string(\(dataType.rawValue))")
        return dataType == .fileURL ? files.first?.absoluteString : nil
    }

    /// The first file URL type among `types`.
    override package func availableType(from types: [NSPasteboard.PasteboardType]) -> NSPasteboard.PasteboardType? {
        reads.append("availableType")
        return files.isEmpty ? nil : types.first { $0 == .fileURL }
    }

    /// No property lists.
    override package func propertyList(forType dataType: NSPasteboard.PasteboardType) -> Any? {
        reads.append("propertyList(\(dataType.rawValue))")
        return nil
    }

    /// No items: a destination that reads items gets none (the app's reads files through `readObjects`).
    override package var pasteboardItems: [NSPasteboardItem]? {
        reads.append("pasteboardItems")
        return []
    }

    /// Nothing is written.
    override package func clearContents() -> Int {
        reads.append("clearContents")
        return 0
    }

    /// Nothing is written.
    override package func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        reads.append("writeObjects")
        return false
    }

    /// Nothing is written.
    override package func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        reads.append("setData")
        return false
    }

    /// Nothing is written.
    override package func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        reads.append("setString")
        return false
    }
}
