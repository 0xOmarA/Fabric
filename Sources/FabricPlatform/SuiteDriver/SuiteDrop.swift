package import AppKit
internal import Foundation

/// The in-app driver's `drop` step (`axdrive --in-app <socket> drop <pid> <query> <x,y|middle> <file>...`): hands the
/// window a drop of files at a point the way AppKit hands a drag from Finder to its destination, with no drag session
/// and never the general or the drag pasteboard.
///
/// A real drop on a test copy needs a drag session started by another process, which moves the Mac's pointer and posts
/// events to the whole login session; neither is allowed while the owner works at this Mac. So the step finds the
/// destination as AppKit does for a drag over that point: the frontmost of the app's visible windows that holds the
/// point, the view the window's own hit test finds there (from the content view, as `first-click` reads it), and from
/// it up through its superviews the first view registered for a type the drag carries (`registerForDraggedTypes`).
/// It then calls that view's dragging-destination methods in AppKit's order with a stand-in for the dragging info
/// (`SuiteDraggingInfo`). Its pasteboard is a private one of the step's own (`NSPasteboard.withUniqueName()`) holding
/// only the files' URLs, released as the step ends: AppKit refuses a pasteboard of any other class (`+[NSPasteboard
/// allocWithZone:]` answers a subclass with an unrecognised selector), so a pasteboard with no name anyone else knows
/// is the nearest to none; the general pasteboard and the drag pasteboard are never touched.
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
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects(files.map { $0 as NSURL })
        let info = SuiteDraggingInfo(pasteboard: pasteboard, files: files.count, location: point, window: window, sequence: sequence)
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
    /// A local drag identifies the source view. A drag from another application has none.
    private weak var sourceView: NSView?
    package var draggingSource: Any? { sourceView }
    /// The formation of the items.
    package var draggingFormation: NSDraggingFormation = .default
    /// Whether the image would slide to the destination.
    package var animatesToDestination = false
    /// How many items the destination said it takes.
    package var numberOfValidItemsForDrop: Int
    /// No spring loading.
    package var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    /// A drag of `files` files on `pasteboard` at `location` in `window`, numbered `sequence`.
    package init(pasteboard: NSPasteboard, files: Int, location: NSPoint, window: NSWindow, sequence: Int, source: NSView? = nil) {
        sourceView = source
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingDestinationWindow = window
        draggingSequenceNumber = sequence
        numberOfValidItemsForDrop = files
    }

    /// The image never slides.
    package func slideDraggedImage(to screenPoint: NSPoint) {}

    /// No items are enumerated: a destination reads the files from the pasteboard, as the app's does.
    package func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    /// Nothing springs.
    package func resetSpringLoading() {}
}

/// Drives a local table drag without taking the user's system drag session or drag pasteboard.
@MainActor
package protocol SuiteListDragging: NSView {
    func suiteDrag(phase: String, row: Int) -> String?
}
