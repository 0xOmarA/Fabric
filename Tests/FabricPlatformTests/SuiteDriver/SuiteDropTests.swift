import AppKit
import FabricPlatform
import Foundation
import Testing

/// The in-app driver's `drop` step: the view AppKit would hand a drag of files at a point (the hit view or the first of
/// its superviews registered for file URLs), the dragging-destination calls in AppKit's order with a stand-in dragging
/// info, on a pasteboard of the drop's own, never the general or the drag pasteboard. Row C5 drops a file on a test copy
/// through it, since a real drag session would move the Mac's pointer.
@MainActor
struct SuiteDropTests {
    /// A drop target that records every dragging-destination call, answering `offer` while the drag is over it and
    /// reading the files from the drag's pasteboard when it is dropped.
    final class Target: NSView {
        /// The calls, in order.
        var calls: [String] = []
        /// The files the drop carried.
        var dropped: [URL] = []
        /// What the target offers while the drag is over it.
        var offer: NSDragOperation = .copy
        /// The names of the pasteboards the drop came on.
        var pasteboards: [NSPasteboard.Name] = []

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            calls.append("entered")
            return offer
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            calls.append("updated")
            return offer
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) {
            calls.append("exited")
        }

        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            calls.append("prepare")
            return true
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            calls.append("perform")
            pasteboards.append(sender.draggingPasteboard.name)
            dropped = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            return !dropped.isEmpty
        }

        override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
            calls.append("conclude")
        }

        override func draggingEnded(_ sender: any NSDraggingInfo) {
            calls.append("ended")
        }
    }

    /// The files of a drop (never read: the step hands their URLs on).
    static let files = [URL(filePath: "/Volumes/Scratch/C5/notes.txt"), URL(filePath: "/Volumes/Scratch/C5/plan.pdf")]

    /// A window that is never shown: a target registered for file URLs holding a plain view, and beside it a plain view
    /// in no registered view.
    func window() -> (NSWindow, Target) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let target = Target(frame: NSRect(x: 0, y: 0, width: 140, height: 100))
        target.registerForDraggedTypes([.fileURL])
        target.addSubview(NSView(frame: NSRect(x: 10, y: 10, width: 60, height: 30)))
        content.addSubview(target)
        content.addSubview(NSView(frame: NSRect(x: 160, y: 10, width: 120, height: 80)))
        window.contentView = content
        return (window, target)
    }

    /// A drop on a plain view inside the target reaches the target, as AppKit hands a drag to the first registered view
    /// from the hit up; it gets AppKit's calls in order and reads the files, which the step names in its answer.
    @Test func dropReachesTheRegisteredViewAboveTheHitInAppKitsOrder() throws {
        // Arrange
        let (window, target) = window()

        // Act
        let line = SuiteDrop.drop(files: Self.files, at: NSPoint(x: 20, y: 20), in: window, sequence: 1)

        // Assert
        #expect(target.calls == ["entered", "updated", "prepare", "perform", "conclude", "ended"])
        #expect(target.dropped == Self.files)
        #expect(line["destination"] as? String == "Target")
        #expect(line["performed"] as? Bool == true)
        #expect(line["calls"] as? [String] == [
            "draggingEntered=copy", "draggingUpdated=copy", "prepareForDragOperation=true", "performDragOperation=true", "concludeDragOperation",
            "draggingEnded",
        ])
    }

    /// A drop where no view from the hit up is registered for file URLs reaches nobody.
    @Test func dropWithoutARegisteredViewReachesNobody() throws {
        // Arrange
        let (window, target) = window()

        // Act
        let line = SuiteDrop.drop(files: Self.files, at: NSPoint(x: 200, y: 50), in: window, sequence: 2)

        // Assert
        #expect(line["destination"] is NSNull)
        #expect(target.calls.isEmpty)
    }

    /// A target that offers no operation is told the drag left and ended, and never asked to perform it.
    @Test func targetThatOffersNothingIsNeverDroppedOn() throws {
        // Arrange
        let (window, target) = window()
        target.offer = []

        // Act
        let line = SuiteDrop.drop(files: Self.files, at: NSPoint(x: 20, y: 20), in: window, sequence: 3)

        // Assert
        #expect(target.calls == ["entered", "updated", "exited", "ended"])
        #expect(line["performed"] as? Bool == false)
    }

    /// The drop comes on a pasteboard of its own, never the general or the drag pasteboard, and each drop on a new one.
    @Test func dropComesOnAPasteboardOfItsOwn() throws {
        // Arrange
        let (window, target) = window()

        // Act
        _ = SuiteDrop.drop(files: Self.files, at: NSPoint(x: 20, y: 20), in: window, sequence: 4)
        _ = SuiteDrop.drop(files: Self.files, at: NSPoint(x: 20, y: 20), in: window, sequence: 5)

        // Assert
        #expect(target.pasteboards.count == 2)
        #expect(Set(target.pasteboards).count == 2)
        #expect(!target.pasteboards.contains(.general) && !target.pasteboards.contains(.drag))
    }
}
