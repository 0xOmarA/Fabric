package import AppKit
internal import FabricPresentation
internal import FabricRichText
internal import FabricStrings

/// The timeline's custom rotors (ES 1.8.9): links, mentions and unread messages, so a VoiceOver user jumps between
/// the rows that hold them without reading every row.
///
/// A rotor searches the window's rows from the current item in the requested direction and returns the matching
/// row's view, created if it is not loaded yet; the table scrolls it into view.
///
/// ```swift
/// table.setAccessibilityCustomRotors(rotors.rotors)
/// ```
package final class TimelineRotors: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    /// The timeline searched.
    private weak var timeline: TimelineViewController?
    /// The rotors, retained here because a rotor holds its search delegate weakly.
    package private(set) var rotors: [NSAccessibilityCustomRotor] = []
    /// What each rotor finds.
    private var kinds: [ObjectIdentifier: RotorKind] = [:]

    /// The rotors of `timeline`.
    package init(timeline: TimelineViewController) {
        self.timeline = timeline
        super.init()
        for kind in RotorKind.allCases {
            let rotor = NSAccessibilityCustomRotor(label: kind.label, itemSearchDelegate: self)
            kinds[ObjectIdentifier(rotor)] = kind
            rotors.append(rotor)
        }
    }

    /// The next or previous row the rotor finds, from the current item.
    package func rotor(
        _ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let timeline, let kind = kinds[ObjectIdentifier(rotor)] else {
            return nil
        }
        let rows = timeline.displayed
        let current = (searchParameters.currentItem?.targetElement as? TimelineRowView)?.item.flatMap { item in
            rows.firstIndex { $0.id == item.id }
        }
        let firstUnread = rows.firstIndex { $0.id == .readMarker }
        let candidates: [Int] =
            switch searchParameters.searchDirection {
            case .next: Array(((current.map { $0 + 1 }) ?? 0)..<rows.count)
            case .previous: Array((0..<(current ?? rows.count)).reversed())
            @unknown default: []
            }
        guard let found = candidates.first(where: { kind.matches(rows[$0], at: $0, firstUnread: firstUnread) }) else {
            return nil
        }
        timeline.table.scrollRowToVisible(found)
        guard let view = timeline.table.rowView(atRow: found, makeIfNecessary: true) else {
            return nil
        }
        return NSAccessibilityCustomRotor.ItemResult(targetElement: view)
    }
}

/// What a rotor finds.
nonisolated private enum RotorKind: CaseIterable {
    /// Rows whose message holds a web link.
    case links
    /// Rows whose message mentions someone or a room.
    case mentions
    /// Messages after the read marker.
    case unread

    /// The rotor's name.
    var label: String {
        switch self {
        case .links: L10n.rotorLinks()
        case .mentions: L10n.rotorMentions()
        case .unread: L10n.rotorUnread()
        }
    }

    /// Whether the row at `index` is one the rotor finds.
    func matches(_ item: TimelineItem, at index: Int, firstUnread: Int?) -> Bool {
        guard case .message(let message) = item.content else {
            if case .unread = self, let firstUnread, index > firstUnread, case .media = item.content {
                return true
            }
            return false
        }
        switch self {
        case .links: return DocumentScan.contains(message.document.blocks, .link)
        case .mentions: return DocumentScan.contains(message.document.blocks, .mention)
        case .unread: return firstUnread.map { index > $0 } ?? false
        }
    }
}

/// Searches a document for inline content of one kind.
nonisolated private enum DocumentScan {
    /// The inline kinds searched for.
    enum Target {
        /// A web link.
        case link
        /// A pill.
        case mention
    }

    /// Whether `blocks` hold an inline of `target`'s kind.
    static func contains(_ blocks: [RichBlock], _ target: Target) -> Bool {
        blocks.contains { block in
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines): contains(inlines, target)
            case .quote(let inner), .maths(_, let inner): contains(inner, target)
            case .list(_, let items): items.contains { contains($0, target) }
            case .details(let summary, let body): contains(summary, target) || contains(body, target)
            case .table(let table): (table.header + table.body).contains { row in row.cells.contains { contains($0.content, target) } }
            case .codeBlock, .rule: false
            }
        }
    }

    /// Whether `inlines` hold an inline of `target`'s kind.
    static func contains(_ inlines: [RichInline], _ target: Target) -> Bool {
        inlines.contains { inline in
            switch (inline, target) {
            case (.link, .link), (.mention, .mention): true
            case (.link(_, let children), .mention), (.mention(_, let children, _), .link), (.styled(_, let children), _),
                (.colored(_, let children), _), (.spoiler(_, let children), _), (.maths(_, let children), _):
                contains(children, target)
            case (.text, _), (.inlineImage, _), (.lineBreak, _): false
            }
        }
    }
}
