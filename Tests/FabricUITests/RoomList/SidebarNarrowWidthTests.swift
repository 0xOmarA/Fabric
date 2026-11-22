import AppKit
import enum FabricComponents.StandardRowGeometry
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricUI
import Foundation
import Testing

/// The list pane's rows at every width a person can give the pane (DESIGN.md 3.3.3, C34): from the narrowest the split
/// view allows to the widest a drag gives (each view's default among them), in 10 pt steps, the Home list's compact rows and the DMs view's standard
/// rows with real-shaped content (long names, a group of five, a two-line preview, a time, a count, a mention, a
/// presence dot, a photo, the selected and hovered pills). At each width no two parts of a row overlap and every part
/// lies inside its row; only text gives way, with an ellipsis. With `FABRIC_SIDEBAR_RENDERS` naming a folder, each
/// width's pane is also drawn at 2x into it, for the eye.
@MainActor
@Suite struct SidebarNarrowWidthTests {
    /// The narrowest list pane the split view allows: its list item's minimum thickness.
    static let narrowest = MainSplitViewController(list: NSViewController(), conversation: NSViewController(), right: NSViewController())
        .listItem.minimumThickness
    /// The Home list's widths: the narrowest to the widest a drag gives, 10 pt apart.
    static let homeWidths = Array(stride(from: narrowest, through: MainSplitViewController.listMaximum, by: 10))
    /// The DMs view's widths: the narrowest to the widest a drag gives, 10 pt apart.
    static let directMessagesWidths = Array(stride(from: narrowest, through: MainSplitViewController.listMaximum, by: 10))

    /// At every Home width, each compact row's parts neither overlap nor leave the row, and each name keeps room for at
    /// least its first letters and the ellipsis.
    @Test func homeRowsKeepTheirPartsApartAtEveryWidth() throws {
        // Arrange
        let samples = try SidebarSamples.home()

        // Act
        let faults = Self.homeWidths.flatMap { width in
            samples.flatMap { sample in Self.faults(of: Self.laidOut(sample, density: .compact, width: width), width: width) }
        }

        // Assert
        #expect(faults == [])
    }

    /// At every DMs width, each standard row's parts neither overlap nor leave the row, and each name keeps room for at
    /// least its first letters and the ellipsis.
    @Test func directMessagesRowsKeepTheirPartsApartAtEveryWidth() throws {
        // Arrange
        let samples = try SidebarSamples.directMessages()

        // Act
        let faults = Self.directMessagesWidths.flatMap { width in
            samples.flatMap { sample in Self.faults(of: Self.laidOut(sample, density: .standard, width: width), width: width) }
        }

        // Assert
        #expect(faults == [])
    }

    /// A direct message's date moves to the first preview line once the name would get less than the 64 pt floor: at
    /// 200 pt the name keeps the floor and the date sits on the preview line, the preview's second line keeps the whole
    /// width; at 288 pt the date stays beside the name (A14).
    @Test func aNarrowDirectMessageDateMovesToThePreviewLine() throws {
        // Arrange
        let dated = { (name: String, preview: String) throws -> RoomListItem in
            let local = name.lowercased().filter(\.isLetter)
            return RoomListItem(
                id: try RoomId("!dm-\(local):example.org"), section: .rooms, title: .plain(UserText(name)), avatar: .none,
                preview: .text(UserText(preview)), badge: .notify(.exact(1)), directness: .direct, encryption: .unknown, sendQueue: .empty,
                health: .healthy, directMessageDate: DirectMessageDate(preview: 0), directPeer: try UserId("@\(local):example.org"))
        }
        let samples = [
            SidebarSample(item: try dated("Folding paper circle", "Bring the square sheets and the bone folder for the crane pattern"), time: "12:37 AM"),
            SidebarSample(item: try dated("River conversation", "The water was high after the rain"), time: "Wednesday"),
        ]
        let floor: CGFloat = 64

        // Act
        let narrow = samples.map { Self.laidOut($0, density: .standard, width: 200) }
        let wide = samples.map { Self.laidOut($0, density: .standard, width: 288) }
        let faults = narrow.flatMap { Self.faults(of: $0, width: 200) } + wide.flatMap { Self.faults(of: $0, width: 288) }
        let time = { (row: RoomListRowView) in row.shownParts.first { $0.part == "time" }?.frame }
        let narrowDates = narrow.map(time)
        let wideDates = wide.map(time)

        // Assert
        #expect(faults == [])
        #expect(narrow.allSatisfy { $0.partFrames.name.width >= floor })
        #expect(narrowDates.allSatisfy { ($0?.minY ?? 0) >= StandardRowGeometry.previewTop })
        #expect(zip(wide, wideDates).allSatisfy { row, date in date.map { abs($0.midY - row.partFrames.name.midY) <= 1 } ?? false })
        let tails = narrow[0].previewLineFrames.map(\.frame)
        #expect(tails.count == 2 && tails[1].width > tails[0].width && tails[1].maxX >= (narrowDates[0]?.maxX ?? .infinity) - 0.5)
    }

    /// Draws each pane at each width at 2x (light), into `FABRIC_SIDEBAR_RENDERS` when it names a folder.
    @Test func panesRenderAtEveryWidth() throws {
        // Arrange
        let folder = ProcessInfo.processInfo.environment["FABRIC_SIDEBAR_RENDERS"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        let home = try SidebarSamples.home()
        let directMessages = try SidebarSamples.directMessages()

        // Act
        let pictures = try Self.homeWidths.map { width in
            ("home-\(Int(width)).png", try Self.render(home, density: .compact, width: width, header: ListHeaderContent(title: "example.org", topic: nil, filter: nil)))
        } + Self.directMessagesWidths.map { width in
            (
                "dms-\(Int(width)).png",
                try Self.render(
                    directMessages, density: .standard, width: width,
                    header: ListHeaderContent(title: "Direct messages", topic: nil, filter: nil, kind: .directMessages))
            )
        }
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, png) in pictures {
                try png.write(to: folder.appending(path: name))
            }
        }

        // Assert
        #expect(pictures.allSatisfy { !$0.1.isEmpty })
    }

    /// `sample`'s row laid out `width` wide at `density`.
    static func laidOut(_ sample: SidebarSample, density: RoomListDensity, width: CGFloat) -> RoomListRowView {
        let tall = density == .standard ? StandardRowGeometry.height(previewLines: 2) : FabricMetric.listRowPitch(.medium)
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: width, height: tall))
        row.configure(sample.item, density: density, locale: Locale(identifier: "en_US_POSIX"), time: sample.time, avatars: sample.avatars, presence: sample.presence)
        sample.avatars.deliverToAll(SidebarSamples.photo)
        row.isSelected = sample.selected
        if sample.hovered {
            row.showHover(true)
        }
        row.layoutSubtreeIfNeeded()
        if density == .standard {
            // The list gives a standard row the height of the preview lines it lays out at this width.
            row.frame.size.height = StandardRowGeometry.height(previewLines: row.previewLines)
            row.needsLayout = true
            row.layoutSubtreeIfNeeded()
        }
        return row
    }

    /// What is wrong with `row` at `width`: parts that overlap, parts outside the row, a name with no room left.
    static func faults(of row: RoomListRowView, width: CGFloat) -> [String] {
        let title = row.item.map { RoomListText.title($0.title, locale: Locale(identifier: "en_US_POSIX")) } ?? "?"
        let at = "\(title) at \(Int(width))"
        let parts = row.shownParts
        var faults: [String] = []
        for part in parts where !row.bounds.insetBy(dx: -0.5, dy: -0.5).contains(part.frame) {
            faults.append("\(at): \(part.part) \(part.frame) leaves the row \(row.bounds)")
        }
        for (index, first) in parts.enumerated() {
            for second in parts.dropFirst(index + 1) {
                let overlap = first.frame.intersection(second.frame)
                if !overlap.isNull, overlap.width > 0.5, overlap.height > 0.5 {
                    faults.append("\(at): \(first.part) \(first.frame) overlaps \(second.part) \(second.frame)")
                }
            }
        }
        if row.partFrames.name.width < Self.nameFloor {
            faults.append("\(at): the name is \(row.partFrames.name.width) wide")
        }
        if let avatar = parts.first(where: { $0.part == "avatar" || $0.part == "countTile" })?.frame, abs(avatar.width - avatar.height) > 0.5 {
            faults.append("\(at): the avatar is squeezed to \(avatar.size)")
        }
        return faults
    }

    /// The least a name keeps: two letters and the ellipsis at 15 pt, with the label's padding.
    static let nameFloor: CGFloat = 30

    /// The pane as drawn `width` wide: the list header, a section header and `samples`' rows at `density`, on the
    /// pane's wash, at 2x.
    static func render(_ samples: [SidebarSample], density: RoomListDensity, width: CGFloat, header: ListHeaderContent) throws -> Data {
        let rows = samples.map { laidOut($0, density: density, width: width) }
        let headerHeight = MetricToken.listHeader.numbers[1]
        let section = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: width, height: FabricMetric.listRowPitch(.medium)))
        section.configure(SidebarHeader(section: density == .standard ? .directMessages : .rooms, collapsed: false, first: true, count: samples.count))
        let height = headerHeight + section.frame.height + rows.reduce(0) { $0 + $1.frame.height } + 16
        let pane = WashedPane(frame: NSRect(x: 0, y: 0, width: width, height: height))
        pane.appearance = NSAppearance(named: .aqua)
        let list = ListHeaderView(frame: NSRect(x: 0, y: 0, width: width, height: headerHeight))
        list.show(header)
        pane.addSubview(list)
        var y = headerHeight
        section.frame.origin.y = y
        pane.addSubview(section)
        y += section.frame.height
        for row in rows {
            row.frame.origin.y = y
            pane.addSubview(row)
            y += row.frame.height
        }
        pane.layoutSubtreeIfNeeded()
        let bitmap = try GalleryRenderer.blankBitmap(size: pane.bounds.size)
        pane.cacheDisplay(in: pane.bounds, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}

/// The list pane's wash behind the rows, top-down.
private final class WashedPane: NSView {
    /// Top-down, as the list.
    override var isFlipped: Bool {
        true
    }

    /// The pane's opaque wash.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.resolved(.listWashOpaque, in: DesignAppearance(effectiveAppearance, contrast: .standard)).color.setFill()
        bounds.fill()
    }
}

/// One row of a sample pane: its item and what the row is given beside it.
@MainActor
struct SidebarSample {
    /// The item.
    let item: RoomListItem
    /// The standard row's time.
    var time = ""
    /// The person's presence on a one-to-one row.
    var presence: PresenceSource?
    /// Whether the row is selected.
    var selected = false
    /// Whether the pointer is over the row.
    var hovered = false
    /// The photos the row asks for.
    let avatars = RecordingRoomAvatars()
}

/// Real-shaped rows for the Home list and the DMs view.
@MainActor
enum SidebarSamples {
    /// A small photo every subscribed avatar receives.
    static let photo: CGImage = {
        guard let bitmap = try? GalleryRenderer.blankBitmap(size: CGSize(width: 8, height: 8)), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            preconditionFailure("an 8 pt bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(srgbRed: 0.2, green: 0.5, blue: 0.7, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.cgImage else {
            preconditionFailure("the bitmap's image")
        }
        return image
    }()

    /// The Home list's compact rows: a long room name with a count, a muted room, a long one-to-one name with a mention
    /// and presence, a group of five with a failed send and degraded federation, a person with a photo, the selected
    /// row and a hovered row.
    static func home() throws -> [SidebarSample] {
        [
            SidebarSample(item: try item("design-review-and-planning-for-the-q3-roadmap", badge: .notify(.exact(12)), access: .open)),
            SidebarSample(item: try item("announcements-company-wide", alerts: .hidden)),
            SidebarSample(item: try person("Alexandra Konstantinopoulou-Whitfield", badge: .highlight(.exact(3))), presence: .person(.online)),
            SidebarSample(item: try group(badge: .notify(.exact(1)), send: .failed, health: .degraded)),
            SidebarSample(item: try person("Sam Taylor", photo: true), presence: .person(.unavailable)),
            SidebarSample(item: try item("general"), selected: true),
            SidebarSample(item: try item("random-and-off-topic-chatter", badge: .notify(.atLeast(99))), hovered: true),
        ]
    }

    /// The DMs view's standard rows: a long name with a two-line preview, a count and presence; a group of five with a
    /// mention; a person with a photo; a 99+ count with a date; the selected row and a hovered row.
    static func directMessages() throws -> [SidebarSample] {
        [
            SidebarSample(
                item: try person(
                    "Alexandra Konstantinopoulou-Whitfield", badge: .notify(.exact(2)),
                    preview: "Can you send me the slides from yesterday's design review before the planning meeting?"),
                time: "Yesterday", presence: .person(.online)),
            SidebarSample(
                item: try group(badge: .highlight(.exact(1)), preview: "Sam: bring the extra rope for the second pitch tomorrow morning"),
                time: "9:12 AM"),
            SidebarSample(item: try person("Sam Taylor", photo: true, preview: "See you there"), time: "Wednesday", presence: .person(.unavailable)),
            SidebarSample(item: try person("Noor Haddad", badge: .notify(.atLeast(99)), preview: "Thanks!"), time: "11/04/26"),
            SidebarSample(item: try person("Maya Lindqvist", preview: "Thursday works for me."), time: "8:03 AM", selected: true),
            SidebarSample(item: try person("Ben Okafor", preview: "On my way"), time: "Monday", hovered: true),
        ]
    }

    /// A room.
    static func item(
        _ name: String, badge: RoomBadge = .none, alerts: RowAlerts = .shown, access: RoomAccessGlyph = .closed, send: SendQueueState = .empty,
        health: SummaryHealth = .healthy
    ) throws -> RoomListItem {
        RoomListItem(
            id: try RoomId("!\(name.count)\(name.prefix(6).filter(\.isLetter)):example.org"), section: .rooms, title: .plain(UserText(name)), avatar: .none,
            preview: .none, badge: badge, directness: .notDirect, encryption: .unknown, sendQueue: send, health: health, access: access, alerts: alerts)
    }

    /// A one-to-one conversation with `name`.
    static func person(_ name: String, badge: RoomBadge = .none, photo: Bool = false, preview: String? = nil) throws -> RoomListItem {
        let local = name.lowercased().filter(\.isLetter)
        return RoomListItem(
            id: try RoomId("!dm-\(local):example.org"), section: .rooms, title: .plain(UserText(name)), avatar: .none,
            preview: preview.map { .text(UserText($0)) } ?? .none, badge: badge, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy,
            directPeer: try UserId("@\(local):example.org"), personAvatar: photo ? try MxcUri("mxc://example.org/\(local)") : nil)
    }

    /// A group conversation with five others.
    static func group(badge: RoomBadge, send: SendQueueState = .empty, health: SummaryHealth = .healthy, preview: String? = nil) throws -> RoomListItem {
        RoomListItem(
            id: try RoomId("!group-five:example.org"), section: .rooms,
            title: .sentence(.heroesAndOthers([UserText("Ava Chen"), UserText("Ben Okafor"), UserText("Chloé Martin")], others: 2)), avatar: .none,
            preview: preview.map { .text(UserText($0)) } ?? .none, badge: badge, directness: .direct, encryption: .unknown, sendQueue: send, health: health,
            otherMembers: 5, groupLead: try UserId("@ava:example.org"))
    }
}
