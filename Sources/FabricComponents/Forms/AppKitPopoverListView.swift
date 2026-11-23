package import AppKit

/// The native C66 list places a fixed title above compact groups and bounds the scrolling document.
package final class AppKitPopoverListView: NSView {
    /// Width of the popover content.
    private static let width: CGFloat = 300
    /// Tallest list, including the title.
    private static let tallest: CGFloat = 420
    /// Height of the title row.
    private static let titleRow: CGFloat = 36
    /// Height of a compact heading or person.
    package static var rowHeight: CGFloat { CompactListRowVariant.poll.height }
    /// Side of the portrait used by the compact row.
    package static let avatarSide = CompactListRowVariant.pictureSide
    /// Space under each group, including the last.
    private static let groupGap: CGFloat = 8
    /// Side clearance on the heading.
    private static let inset: CGFloat = 12

    /// The marked typographic roles and ink chosen by the host.
    package struct Look {
        /// Type for the fixed title, count or group heading, person, and optional detail.
        package let fonts: (title: NSFont, group: NSFont, name: NSFont, detail: NSFont)
        /// Primary name and heading ink.
        package let body: NSColor
        /// Secondary count and detail ink.
        package let metadata: NSColor

        /// Supplies existing semantic styles for the four lines.
        package init(fonts: (title: NSFont, group: NSFont, name: NSFont, detail: NSFont), body: NSColor, metadata: NSColor) {
            self.fonts = fonts
            self.body = body
            self.metadata = metadata
        }
    }

    /// One group, including the empty group whose heading reports zero.
    package struct Group {
        /// Name displayed before the count.
        package let title: String
        /// Number displayed beside this name.
        package let count: Int
        /// Visible people in order.
        package let rows: [Person]

        /// Builds a group with the spoken count and its visible people.
        package init(title: String, count: Int, rows: [Person]) {
            self.title = title
            self.count = count
            self.rows = rows
        }
    }

    /// Content shown while the list loads, is empty, or can retry a failed read.
    package struct Feedback {
        /// The existing form status and available action.
        let view: NSView
        /// The measure below the fixed title.
        package let height: CGFloat

        /// Keeps the status in the same popover as its results.
        package init(view: NSView, height: CGFloat) {
            self.view = view
            self.height = height
        }
    }

    /// A displayed person and the portrait supplied by the account.
    package struct Person {
        /// Name used for the row and its accessible label.
        package let name: String
        /// Trailing text, when present.
        package let detail: String?
        /// The existing account-bound portrait.
        package let avatar: NSView

        /// Forms a compact line from its visible values.
        package init(name: String, detail: String?, avatar: NSView) {
            self.name = name
            self.detail = detail
            self.avatar = avatar
        }
    }

    /// The native rows and their semantic identities in reading order.
    private var entries: [(kind: PopoverListLine.Kind, row: CompactListRowView)] = []
    /// The current frames inside the scroll document.
    package var lines: [PopoverListLine] {
        entries.map { PopoverListLine(kind: $0.kind, frame: $0.row.frame) }
    }
    /// The scroll viewport below the fixed heading.
    package let scroll: NSScrollView
    /// Heading outside the scroll viewport.
    package let heading: NSTextField

    /// Fits the groups and their gaps before the viewport caps their height.
    private static func listHeight(rowCounts: [Int]) -> CGFloat {
        rowCounts.reduce(0) { height, count in height + rowHeight * CGFloat(1 + count) + groupGap }
    }

    /// Size for a list of groups with the given visible row counts.
    package static func size(rowCounts: [Int], feedbackHeight: CGFloat? = nil) -> NSSize {
        if let feedbackHeight {
            return NSSize(width: width, height: titleRow + feedbackHeight)
        }
        return NSSize(width: width, height: min(titleRow + listHeight(rowCounts: rowCounts), tallest))
    }

    /// Arranges a fixed title and a scrolling document of groups.
    package init(title: String, groups: [Group], look: Look, feedback: Feedback? = nil) {
        let rowCounts = groups.map { $0.rows.count }
        let size = Self.size(rowCounts: rowCounts, feedbackHeight: feedback?.height)
        heading = NSTextField(labelWithString: title)
        heading.font = look.fonts.title
        heading.textColor = look.body
        heading.lineBreakMode = .byTruncatingTail
        heading.maximumNumberOfLines = 1
        heading.setAccessibilityRole(.staticText)
        heading.cell?.setAccessibilityRole(.staticText)
        heading.frame = NSRect(x: Self.inset, y: size.height - (Self.titleRow + 18) / 2, width: Self.width - 2 * Self.inset, height: 18)
        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.width, height: size.height - Self.titleRow))
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        super.init(frame: NSRect(origin: .zero, size: size))
        addSubview(heading)
        if let feedback {
            feedback.view.frame = scroll.frame
            addSubview(feedback.view)
            return
        }
        guard !groups.isEmpty else { return }
        let height = Self.listHeight(rowCounts: rowCounts)
        let document = FlippedFormDocumentView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        document.translatesAutoresizingMaskIntoConstraints = false
        install(groups, look: look, in: document)
        scroll.documentView = document
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.heightAnchor.constraint(equalToConstant: height),
        ])
        addSubview(scroll)
    }

    /// Content is provided through the popover initializer.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The list is the popover's one keyboard stop, so Tab and arrows act on it rather than the window under it (B-109).
    override package var acceptsFirstResponder: Bool { true }

    /// The popover is the stop's outline: no ring is drawn over its own title and rows.
    override package var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    /// Keys are read through the system's key bindings (arrows, page keys, Tab, Escape).
    override package func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    /// Tab moves to the next stop of the popover's own window (a status's Try Again), or stays on the list when it is
    /// the only one; the window under the popover is not in that loop.
    override package func insertTab(_ sender: Any?) {
        AppKitFormWindow.containing(self)?.selectNextKeyView(sender)
    }

    /// ⇧Tab moves to the previous stop of the popover's own window, as Tab does.
    override package func insertBacktab(_ sender: Any?) {
        AppKitFormWindow.containing(self)?.selectPreviousKeyView(sender)
    }

    /// Closes the popover that holds the list; Escape calls it (B-109).
    package var escape: (() -> Void)?

    /// Escape closes the popover through its owner. Without an owner's handler it goes to the next responder, the
    /// superview chain AppKit keeps alive while the list is shown, read through key-value coding, a strong reference,
    /// because the property itself is `unowned(unsafe)`.
    override package func cancelOperation(_ sender: Any?) {
        if let escape {
            escape()
        } else {
            (value(forKey: "nextResponder") as? NSResponder)?.cancelOperation(sender)
        }
    }

    /// Up arrow shows one more row above.
    override package func moveUp(_ sender: Any?) {
        scrollList(by: -Self.rowHeight)
    }

    /// Down arrow shows one more row below.
    override package func moveDown(_ sender: Any?) {
        scrollList(by: Self.rowHeight)
    }

    /// Page Up shows the previous page of rows.
    override package func scrollPageUp(_ sender: Any?) {
        scrollList(by: -scroll.contentSize.height)
    }

    /// Page Down shows the next page of rows.
    override package func scrollPageDown(_ sender: Any?) {
        scrollList(by: scroll.contentSize.height)
    }

    /// Home shows the first row.
    override package func scrollToBeginningOfDocument(_ sender: Any?) {
        scrollList(by: -.greatestFiniteMagnitude)
    }

    /// End shows the last row.
    override package func scrollToEndOfDocument(_ sender: Any?) {
        scrollList(by: .greatestFiniteMagnitude)
    }

    /// Moves the flipped document's visible top by `distance`, kept inside the document.
    private func scrollList(by distance: CGFloat) {
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let lowest = max(0, document.frame.height - clip.bounds.height)
        let top = min(max(0, clip.bounds.minY + distance), lowest)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
    }

    /// Stacks headings and compact rows from the top with a group-sized gap after each.
    private func install(_ groups: [Group], look: Look, in document: NSView) {
        var y: CGFloat = 0
        for group in groups {
            let heading = CompactListRowView(variant: .poll, role: .group, spoken: "\(group.title), \(group.count)")
            Self.show(group.title, font: look.fonts.group, ink: look.body, in: heading.title)
            Self.show(String(group.count), font: look.fonts.group, ink: look.metadata, in: heading.detail)
            y = append(heading, as: .group(group.title, group.count), at: y, in: document)
            for person in group.rows {
                let spoken = [person.name, person.detail].compactMap(\.self).joined(separator: ", ")
                let entry = CompactListRowView(variant: .poll, leading: person.avatar, spoken: spoken)
                Self.show(person.name, font: look.fonts.name, ink: look.body, in: entry.title)
                if let detail = person.detail {
                    Self.show(detail, font: look.fonts.detail, ink: look.metadata, in: entry.detail)
                } else {
                    entry.detail.isHidden = true
                }
                y = append(entry, as: .person(person.name), at: y, in: document)
            }
            y += Self.groupGap
        }
    }

    /// Places the shared compact row and returns the next vertical origin.
    private func append(_ row: CompactListRowView, as kind: PopoverListLine.Kind, at y: CGFloat, in document: NSView) -> CGFloat {
        let frame = NSRect(x: 0, y: y, width: Self.width, height: Self.rowHeight)
        row.frame = frame
        row.autoresizingMask = [.width]
        document.addSubview(row)
        entries.append((kind, row))
        return frame.maxY
    }

    /// Sets the host-supplied ink and type on a compact row label.
    private static func show(_ text: String, font: NSFont, ink: NSColor, in label: NSTextField) {
        label.stringValue = text
        label.font = font
        label.textColor = ink
    }
}

/// One line in a popover's scrolling document.
nonisolated package struct PopoverListLine: Equatable {
    /// The visible variants of the compact list.
    package enum Kind: Equatable {
        /// A group's header, with its name and count.
        case group(String, Int)
        /// A person's row, with their name.
        case person(String)
    }

    /// The line's semantic role and content.
    package let kind: Kind
    /// Its frame in the scrolling document.
    package let frame: NSRect
}
