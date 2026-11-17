package import AppKit
package import FabricCore
internal import FabricJSON
internal import FabricPresentation
package import FabricStore
internal import FabricSync

/// Dragging a row between the sidebar's sections (DESIGN.md 3.4.7): a drag writes the room's tags, as Slack's drag
/// moves a channel between sections. The list decides where a drop lands and whether the section there takes it
/// (`SidebarDropRules`); the window writes the tags (`SidebarDrop`), reading the stored orders of the target's tag, and
/// `SidebarDropOrder` picks the order written.
///
/// Nothing here is seen by another person: tags are the account's own data. A drag needs a mouse-down the table
/// tracks, which the click that only brings Fabric forward never is (`SidebarFirstClick` takes that click on the row
/// and the table never sees it).
///
/// ```swift
/// SidebarDropRules.accepts(.favourites, from: .rooms, directness: .notDirect, mayMove: true)   // true
/// ```
nonisolated package enum SidebarDropRules {
    /// Whether `row` may be lifted: a joined room's row, never an invitation's, a knocked or held row, or any row while
    /// the account may not tag rooms (a guest).
    package static func draggable(_ row: SidebarRow, mayMove: Bool) -> Bool {
        guard mayMove, case .room(let item, let section) = row, section != .invitations, case .member = item.standing else {
            return false
        }
        return true
    }

    /// Whether `target` takes a room dragged from `source`: Favourites, a user tag and Low Priority take any joined
    /// room (from themselves, a reorder); Rooms takes a room and Direct Messages a direct conversation, each only from
    /// a tag section, whose tag the drop removes; Invitations and a subspace take nothing, and a guest drops nowhere.
    package static func accepts(_ target: SidebarSectionID, from source: SidebarSectionID, directness: Directness, mayMove: Bool) -> Bool {
        guard mayMove else {
            return false
        }
        switch target {
        case .invitations, .subspace: return false
        case .favourites, .userTag, .lowPriority: return source != .invitations
        case .rooms: return directness == .notDirect && isTagSection(source)
        case .directMessages: return directness == .direct && isTagSection(source)
        }
    }

    /// Whether `section` lists rooms by a tag's `order`, where a drop shows its insertion line and writes an order.
    package static func isOrdered(_ section: SidebarSectionID) -> Bool {
        isTagSection(section)
    }

    /// Whether `section` is a tag's: Favourites, a user tag or Low Priority.
    package static func isTagSection(_ section: SidebarSectionID) -> Bool {
        switch section {
        case .favourites, .userTag, .lowPriority: true
        case .invitations, .rooms, .subspace, .directMessages: false
        }
    }
}

/// A drop the list hands to the window.
nonisolated package struct SidebarDrop: Sendable, Equatable {
    /// The dragged room.
    package let room: RoomId
    /// The section it was dragged from.
    package let source: SidebarSectionID
    /// The section it lands in.
    package let target: SidebarSectionID
    /// Where it lands among the target's rows.
    package let place: SidebarDropPlace

    /// A drop from its parts.
    package init(room: RoomId, source: SidebarSectionID, target: SidebarSectionID, place: SidebarDropPlace) {
        self.room = room
        self.source = source
        self.target = target
        self.place = place
    }
}

/// Where a drop lands in its section.
nonisolated package enum SidebarDropPlace: Sendable, Equatable {
    /// Just above this room's row.
    case before(RoomId)
    /// After the section's last row (a drop on its header, or below its last row).
    case end
}

/// The orders a drop into an ordered section writes (3.4.7): the moved room's order between the drop's nearest ordered
/// neighbours; at the end, after the last ordered room; before a room without an order, after the last ordered one;
/// and where no number fits (before a first room at 0, between equal neighbours) the section's ordered rooms are
/// spread over (0, 1) with the moved room in its place, writing only the rooms whose order changes.
nonisolated package enum SidebarDropOrder {
    /// The orders to write for `room` dropped at `place` among `stored`, the tag's rooms in the tag's order with the
    /// order each carries.
    package static func writes(moving room: RoomId, to place: SidebarDropPlace, among stored: [(room: RoomId, order: Double?)]) -> [(room: RoomId, order: Double)] {
        let ordered = stored.filter { $0.room != room }.compactMap { entry in entry.order.map { (room: entry.room, order: $0) } }
        let position: Int =
            switch place {
            case .end: ordered.count
            case .before(let next): ordered.firstIndex { $0.room == next } ?? ordered.count
            }
        let low = position > 0 ? ordered[position - 1].order : nil
        let high = position < ordered.count ? ordered[position].order : nil
        if case .order(let order) = PinOrder.between(low, high) {
            return [(room, order.number.double())]
        }
        var rooms = ordered.map(\.room)
        rooms.insert(room, at: position)
        let held = Dictionary(ordered.map { ($0.room, $0.order) }, uniquingKeysWith: { first, _ in first })
        return rooms.enumerated().compactMap { index, each in
            let spread = Double(index + 1) / Double(rooms.count + 1)
            return held[each] == spread ? nil : (each, spread)
        }
    }
}

/// The pasteboard type of a sidebar row being dragged: the room's ID, which only this list reads.
nonisolated package enum SidebarDragType {
    /// `app.fabric.sidebar-row`.
    package static let row = NSPasteboard.PasteboardType("app.fabric.sidebar-row")
}

/// The drag under way in the list: the row lifted, and the sections that refuse it (drawn at 50 percent).
nonisolated package struct SidebarDragSource: Sendable, Equatable {
    /// The lifted row's room.
    package let room: RoomId
    /// Its section.
    package let section: SidebarSectionID
    /// Whether it is a direct conversation.
    package let directness: Directness
}

/// The drop look of 3.4.7 over the list: `listDropTarget` behind the section that takes the drop, and a 2 pt
/// `listTextUnread` insertion line where the row lands in an ordered section. Two plain layer-backed views the list
/// places in its table, the fill below the rows and the line above them; both hidden while nothing is dropped.
@MainActor
package final class SidebarDropFeedback {
    /// The fill behind the accepting section.
    package let target = SidebarDropLayerView()
    /// The insertion line.
    package let line = SidebarDropLayerView()
    /// The line's thickness.
    package static let lineHeight: CGFloat = 2

    /// Hidden feedback.
    package init() {
        target.isHidden = true
        line.isHidden = true
    }

    /// Shows the fill over `section` and, when given, the line at `lineY`, in `table`, coloured for its appearance.
    package func show(section: NSRect, lineY: CGFloat?, in table: NSTableView) {
        let appearance = DesignAppearance(table.effectiveAppearance, contrast: .standard)
        if !table.subviews.contains(where: { $0 === target }) {
            table.addSubview(target, positioned: .below, relativeTo: nil)
        }
        if table.subviews.last !== line {
            table.addSubview(line, positioned: .above, relativeTo: nil)
        }
        target.fill = FabricColor.resolved(ThemeColourRole.listDropTarget, in: appearance).color
        target.frame = section
        target.isHidden = false
        guard let lineY else {
            line.isHidden = true
            return
        }
        line.fill = FabricColor.resolved(ThemeColourRole.listTextUnread, in: appearance).color
        line.frame = NSRect(x: section.minX + 8, y: lineY - Self.lineHeight / 2, width: max(section.width - 16, 0), height: Self.lineHeight)
        line.isHidden = false
    }

    /// Hides both.
    package func hide() {
        target.isHidden = true
        line.isHidden = true
    }
}

/// A view that is one colour, drawn by its layer.
@MainActor
package final class SidebarDropLayerView: NSView {
    /// The colour.
    package var fill: NSColor = .clear {
        didSet {
            layer?.backgroundColor = fill.cgColor
        }
    }

    /// A layer-backed view.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Never takes the pointer: the rows under it stay the drop's and the click's.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Not an element for VoiceOver: the drop look is decoration.
    package override func isAccessibilityElement() -> Bool {
        false
    }
}
