internal import AppKit
internal import FabricPresentation

/// A drag selection that leaves the message it started in goes on through the messages it reaches, as a transcript in
/// a browser selects (B-130): the first message from the press to its end (or start, dragging up), every message
/// between whole, and the message the pointer reaches up to the pointer; the hover strip stays away while the drag runs,
/// and Copy writes the passage, each message under its sender's name.
extension TimelineViewController {
    /// The drag that started in `row`'s message is at `windowPoint`: the selection spans the messages from there to the
    /// row under the pointer; false while the pointer is still on the row it started in, which then selects alone.
    package func dragSelection(from row: TimelineRowView, to windowPoint: NSPoint) -> Bool {
        let origin = table.row(for: row)
        guard origin >= 0, !displayed.isEmpty else {
            return false
        }
        selectionDragging = true
        hideHoverBar()
        let point = table.convert(windowPoint, from: nil)
        var reached = table.row(at: point)
        if reached < 0 {
            reached = point.y < table.rect(ofRow: 0).minY ? 0 : displayed.count - 1
        }
        guard reached != origin else {
            clearSelections(except: origin)
            spanningSelection = []
            return false
        }
        let downward = reached > origin
        let covered = min(origin, reached)...max(origin, reached)
        clearSelections(except: covered)
        var rows: [TimelineRowID] = []
        for index in covered {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
                continue
            }
            if index == origin {
                view.textView.selectFromPress(towardEnd: downward)
            } else if index == reached {
                view.textView.select(reaching: windowPoint, fromStart: downward)
            } else {
                view.textView.selectAll(nil)
            }
            if view.textView.selectedRange != nil {
                rows.append(displayed[index].id)
            }
        }
        spanningSelection = rows
        return true
    }

    /// A press began a selection in `row`'s message: the other messages' selections go with any span.
    package func selectionBegan(in row: TimelineRowView) {
        let index = table.row(for: row)
        guard index >= 0 else {
            return
        }
        clearSelections(except: index...index)
        spanningSelection = []
    }

    /// The selection drag ended: the hover strip may come back; the span stays for Copy.
    package func dragSelectionEnded() {
        selectionDragging = false
    }

    /// Copy while the selection spans messages: each covered message's selected words under its sender's name, the
    /// messages a blank line apart, on the first message's pasteboard.
    package func copySpanningSelection() -> Bool {
        guard spanningSelection.count > 1 else {
            return false
        }
        var parts: [String] = []
        var pasteboard: NSPasteboard?
        for id in spanningSelection {
            guard let index = displayed.firstIndex(where: { $0.id == id }),
                let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView,
                let text = view.textView.selectedText, !text.isEmpty
            else {
                continue
            }
            pasteboard = pasteboard ?? view.textView.copyPasteboard
            if let header = TimelineRowHeader.header(of: displayed[index].content) {
                parts.append(TimelineText.senderName(header.senderLabel) + "\n" + text)
            } else {
                parts.append(text)
            }
        }
        guard let pasteboard, !parts.isEmpty else {
            return false
        }
        pasteboard.clearContents()
        pasteboard.setString(parts.joined(separator: "\n\n"), forType: .string)
        return true
    }

    /// Clears the selection of every shown message outside `kept`.
    private func clearSelections(except kept: ClosedRange<Int>) {
        let range = table.rows(in: table.visibleRect)
        let shown = max(range.location - 8, 0)..<min(NSMaxRange(range) + 8, displayed.count)
        for index in shown where !kept.contains(index) {
            (table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)?.textView.clearSelection()
        }
    }

    /// Clears the selection of every shown message but the one at `index`.
    private func clearSelections(except index: Int) {
        clearSelections(except: index...index)
    }
}
