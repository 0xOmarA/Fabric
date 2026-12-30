package import AppKit
package import FabricComponents
internal import FabricCore
package import FabricPlatform
internal import FabricPresentation
internal import FabricTextLayout

/// The one cell view of a timeline row, which exists only for Accessibility: it draws nothing, takes no clicks and is
/// no element itself; its one subview is the message's element (`TimelineMessageElement`).
///
/// An assistive application never sees a table's row views. AppKit answers it with an element of its own for each row
/// and, inside it, one for each column's cell. Where a column has no cell view, that cell element copies the row view's
/// label and lists its custom actions twice, and has no children, so a message's links, pills and replies bar cannot be
/// reached, whatever the row view's `accessibilityChildren()` returns. Where the cell has a view, AppKit shows that
/// view inside its cell element instead, and copies the view's label and actions (twice) if the view is an element;
/// this view is not one, so AppKit's cell stays empty and the message's element under it carries the label, the
/// actions once and the parts.
package final class TimelineRowCell: MessageCellView {
    /// The reuse identifier of the timeline's cell views.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("fabric.timeline.cell")

    package let element: TimelineMessageElement
    /// The row view the cell is placed in, set and cleared by that row view (`didAddSubview`, `willRemoveSubview`): a
    /// cell placed in a row is never made to answer for another (`tableView(_:viewFor:row:)`).
    package internal(set) weak var placedIn: TimelineRowView?

    /// An empty cell; the table places it in its row view.
    package init(frame: NSRect = .zero) {
        let element = TimelineMessageElement()
        self.element = element
        super.init(frame: frame, element: element, identifier: Self.reuseIdentifier)
    }
}

/// Binds the shared accessibility cell to the message row and its offscreen description.
package final class TimelineMessageElement: MessageAccessibilityCell {
    /// The live view this element lies in, set when the table places it in a row.
    package internal(set) var row: TimelineRowView? {
        get { source as? TimelineRowView }
        set { source = newValue }
    }

    /// The description for the row when the table has no loaded view for it.
    package internal(set) var standIn: TimelineRowDescription? {
        didSet {
            placeholderLabel = standIn?.label
            placeholderHelp = standIn?.help
        }
    }

    /// Lets a message action run after AppKit has answered the accessibility client.
    package static func afterAnswering(_ work: @escaping @MainActor () -> Void) {
        MessageAccessibilityCell.afterResponding(work)
    }
}

extension TimelineRowView: MessageAccessibilitySource {
    /// A new reaction or a layout pass can redraw the same message before
    /// AppKit returns. A different message or conversation cannot take its action.
    package func forCurrentMessage(_ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let id = item?.id
        let handler = configuration?.handler
        let timeline = handler?.previewTimeline(for: self)
        return { [weak self, weak handler] in
            guard let self, let id, item?.id == id, configuration?.handler === handler,
                  handler?.previewTimeline(for: self) == timeline else { return }
            action()
        }
    }

    /// Exposes the prepared parts or retained native children of this row.
    package func messageAccessibilityChildren(of element: MessageAccessibilityCell) -> [Any] {
        guard messageElement === element else { return [] }
        let parts = accessibilityParts(listedBy: element)
        guard let table = enclosingScrollView?.documentView as? NSTableView, frame.intersects(table.preparedContentRect) else {
            return parts.filter { !($0 is NSAccessibilityElement) }
        }
        return parts
    }
}

/// What the in-app driver reads of a message as it is drawn (`SuiteRows`): its row view's identity and configure count,
/// its label, its cell kind and whether it draws text lines, so a real-app row can tell a row kept from a row made again
/// at every frame of a send.
extension TimelineMessageElement: SuiteDrawnRow {
    /// The body as drawn, without the sender, time, or row background.
    package var suiteBodyView: NSView? {
        guard let text = row?.textView, !text.isHidden, !text.lineFrames.isEmpty else { return nil }
        return text
    }

    /// The row this element lies in, as drawn now; nil before the table places the element in a row.
    package var suiteRowState: SuiteRowState? {
        guard let row else {
            return nil
        }
        /// What the row draws, in the window.
        let drawn = row.drawnInWindow
        let timeline = (row.configuration?.handler as? TimelineViewController)?.shownTimeline
        let thread: String? =
            if case .thread(root: let root)? = timeline?.thread { root.rawValue } else { nil }
        var parts = row.partsInWindow.map { SuiteDrawnPart(name: $0.name, frame: $0.frame) }
        if SuiteRows.isRecording, let body = row.textView.text {
            for frame in row.textView.lineFrames { parts.append(SuiteDrawnPart(name: "bodyLine", frame: frame)) }
            for region in row.textView.regionFrames {
                for frame in region.rects { parts.append(SuiteDrawnPart(name: "bodyLink", frame: frame)) }
            }
            for decoration in body.decorations where decoration.kind == .quoteBar {
                for box in decoration.rects {
                    parts.append(SuiteDrawnPart(name: "quoteBar", frame: CGRect(x: box.x, y: box.y, width: box.width, height: box.height)))
                }
            }
        }
        return SuiteRowState(
            view: "\(ObjectIdentifier(row))", configurations: row.configurationCount, label: accessibilityLabel() ?? "",
            kind: row.identifier?.rawValue ?? "", textDrawn: !row.textView.isHidden && !row.textView.lineFrames.isEmpty,
            lines: drawn.lines.map { SuiteDrawnPart(name: $0.text, frame: $0.frame) },
            marks: drawn.marks.map { SuiteDrawnPart(name: $0.shape, frame: $0.frame) },
            parts: parts, room: timeline?.room.rawValue, thread: thread,
            event: row.configuration?.item.shownEvent?.rawValue, jumpFlash: row.showsJumpBar)
    }
}
