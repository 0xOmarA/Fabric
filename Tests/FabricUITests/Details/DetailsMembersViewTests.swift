import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The Members tab's table (DESIGN.md 3.13.5) as the pointer and the scroll drive it: the hover follows the pointer over
/// member rows, and a paged list asks for its next page once a row near its end appears.
@MainActor
@Suite(.serialized)
struct DetailsMembersViewTests {
    /// What VoiceOver reads for the row whose cell is `cell`: its target's name (the cell itself reads nothing, as AppKit
    /// serves it as the row's cell).
    static func spoken(_ cell: NSView) -> String? {
        cell.subviews.compactMap { $0 as? RowPressTarget }.first?.accessibilityLabel()
    }

    /// Members named "Member n", joined.
    static func content(members count: Int, invited: Int = 0, more: Bool = false) throws -> DetailsMembersContent {
        let members = try (0..<count).map { index in
            DetailsMember(
                id: try UserId("@m\(index):example.org"), name: "Member \(index)", avatar: .person("@m\(index):example.org"))
        }
        let invitedMembers = try (0..<invited).map { index in
            DetailsMember(id: try UserId("@i\(index):example.org"), name: "Invitee \(index)", avatar: .person("@i\(index):example.org"))
        }
        return DetailsMembersContent(
            addPeople: true, partial: false,
            groups: [DetailsMemberGroup(kind: .joined, members: members), DetailsMemberGroup(kind: .invited, members: invitedMembers)], more: more)
    }

    /// Joined members alone are listed under no header, as Slack lists a channel's members; once invited people are
    /// listed too, each group takes its header with its count.
    @Test func joinedMembersAloneTakeNoHeader() throws {
        let alone = try Self.content(members: 3)
        let mixed = try Self.content(members: 3, invited: 1)

        let aloneRows = alone.rows
        let mixedRows = mixed.rows

        #expect(aloneRows.first == .addPeople)
        #expect(!aloneRows.contains { if case .header = $0 { true } else { false } })
        #expect(aloneRows.count == 4)
        #expect(mixedRows[1] == .header(.joined, count: 3))
        #expect(mixedRows[5] == .header(.invited, count: 1))
    }

    /// Slack's Find people field leads the tab: 14.75 pt under the tab's top, 38 pt tall, 28 pt from either side, the list
    /// starting 8 pt under it; its placeholder reads "Find people", and each change of its text
    /// asks for the members the text finds.
    @Test func findMembersFieldLeadsTheTab() throws {
        let view = DetailsMembersView { _ in }
        var asked: [String] = []
        view.onFind = { asked.append($0) }
        let window = Self.shown(view, height: 400)

        view.findField.stringValue = "ali"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.findField))
        let field = view.findField.frame
        let list = view.scrollView.frame
        let top = view.bounds.maxY
        withExtendedLifetime(window) {}

        #expect(top - field.maxY == 14.75, "\(field)")
        #expect(field.height == MemberLookupFieldMetrics.height)
        #expect(field.minX == 28 - MemberLookupFieldMetrics.outset)
        #expect(abs(field.width - (view.bounds.width - 56 + 2 * MemberLookupFieldMetrics.outset)) < 0.01, "\(field) in \(view.bounds)")
        #expect(field.minY - list.maxY == 8, "\(list) under \(field)")
        #expect(view.findField.placeholderString == "Find people")
        #expect(asked == ["ali"])
    }

    @Test func immediateMemberKeysWaitForTheRightPeopleAndCancelOnEdit() throws {
        var opened: [UserId] = []
        let view = DetailsMembersView { if case .member(let id) = $0 { opened.append(id) } }
        let window = Self.shown(view, height: 400)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let people = try Self.content(members: 3).groups[0].members
        func show(_ query: String, _ matches: [DetailsMember]) {
            view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [.init(kind: .joined, members: matches)], filter: MemberFilter(query)))
        }
        func type(_ query: String) throws -> NSTextView {
            window.makeFirstResponder(view.findField)
            let editor = try #require(view.findField.currentEditor() as? NSTextView)
            editor.string = query
            view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.findField))
            return editor
        }
        show("", people)
        let down = #selector(NSResponder.moveDown(_:))
        let enter = #selector(NSResponder.insertNewline(_:))
        var field = try type("member 1")
        #expect(view.control(view.findField, textView: field, doCommandBy: enter))
        field = try type("member 2")
        show("member 1", [people[1]])
        #expect(view.control(view.findField, textView: field, doCommandBy: enter))
        #expect(opened.isEmpty)
        show("member 2", [people[2]])
        #expect(opened == [people[2].id])
        field = try type("mem")
        #expect(view.control(view.findField, textView: field, doCommandBy: down))
        #expect(view.control(view.findField, textView: field, doCommandBy: down))
        #expect(view.control(view.findField, textView: field, doCommandBy: enter))
        show("mem", people)
        #expect(opened == [people[2].id, people[1].id])
        #expect(window.firstResponder === view.table && view.table.selectedRow == 1)

        field = try type("member")
        view.show(DetailsMembersContent(
            addPeople: false, partial: true, groups: [.init(kind: .joined, members: [people[0]])], filter: MemberFilter("member")))
        #expect(view.control(view.findField, textView: field, doCommandBy: enter))
        #expect(window.firstResponder === view.table)
        #expect(opened == [people[2].id, people[1].id])
    }

    /// The tab in a window `height` tall, laid out.
    static func shown(_ view: DetailsMembersView, height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: height), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        view.frame = CGRect(x: 0, y: 0, width: 560, height: height)
        view.layoutSubtreeIfNeeded()
        view.table.layoutSubtreeIfNeeded()
        return window
    }

    /// A pointer event at the middle of `row`, in window coordinates (an exit is handed a move there: the tab reads only
    /// that the pointer left).
    static func pointer(_ type: NSEvent.EventType, overRow row: Int, of view: DetailsMembersView, in window: NSWindow) throws -> NSEvent {
        let rect = view.table.rect(ofRow: row)
        let point = view.table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        return try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))
    }

    /// The pointer over a member row hovers it (the `rowHover` fill and the ⋯ button); over the group header nothing is
    /// hovered; leaving the tab clears the hover.
    @Test func memberRowHoverFollowsThePointer() throws {
        let view = DetailsMembersView { _ in }
        view.show(try Self.content(members: 5, invited: 1))
        let window = Self.shown(view, height: 500)

        view.mouseMoved(with: try Self.pointer(.mouseMoved, overRow: 3, of: view, in: window))
        let overMember = view.hoveredRow
        let cell = view.table.view(atColumn: 0, row: try checkedRow(3, of: view.table.numberOfRows, "the member table"), makeIfNecessary: false)
        cell?.layoutSubtreeIfNeeded()
        let more = (cell as? DetailsMemberCell)?.more
        view.mouseMoved(with: try Self.pointer(.mouseMoved, overRow: 1, of: view, in: window))
        let overHeader = view.hoveredRow
        view.mouseMoved(with: try Self.pointer(.mouseMoved, overRow: 2, of: view, in: window))
        view.mouseExited(with: try Self.pointer(.mouseMoved, overRow: 2, of: view, in: window))
        let afterExit = view.hoveredRow
        view.updateTrackingAreas()

        #expect(try checked(1, of: view.rows, "the member list's rows") == .header(.joined, count: 5))
        #expect(overMember == 3)
        #expect(more?.isHidden == false)
        #expect(overHeader == nil)
        #expect(afterExit == nil)
        #expect(view.trackingAreas.contains { $0.options.contains(.mouseMoved) })
    }

    /// A presence report for one member of a busy room draws that member's row again in place: no row of the table is
    /// made again, the hover stays on the row under the still pointer with its ⋯ button, and the member's row reads the
    /// new presence. A member joining reloads the table, and the hover comes back to the row under the pointer.
    @Test func presenceChangeDoesNotRelayoutOtherMemberRows() throws {
        let view = DetailsMembersView { _ in }
        let content = try Self.content(members: 5, invited: 1)
        view.show(content)
        let window = Self.shown(view, height: 500)
        view.mouseMoved(with: try Self.pointer(.mouseMoved, overRow: 3, of: view, in: window))
        let cells = view.rows.indices.map { view.table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
        let joined = try #require(content.groups.first?.members)
        var reported = joined
        reported[3] = DetailsMember(id: joined[3].id, name: joined[3].name, avatar: joined[3].avatar, presence: .online)

        view.show(
            DetailsMembersContent(
                addPeople: true, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: reported), content.groups[1]]))
        view.layoutSubtreeIfNeeded()
        view.table.layoutSubtreeIfNeeded()
        let after = view.rows.indices.map { view.table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
        let hovered = view.hoveredRow
        let hoveredCell = after[3]
        hoveredCell?.layoutSubtreeIfNeeded()
        let more = (hoveredCell as? DetailsMemberCell)?.more
        let changed = after[5].flatMap(Self.spoken)
        let newcomer = DetailsMember(id: try UserId("@new:example.org"), name: "Newcomer", avatar: .person("@new:example.org"))
        view.show(
            DetailsMembersContent(
                addPeople: true, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: reported + [newcomer]), content.groups[1]]))
        view.table.layoutSubtreeIfNeeded()
        let afterJoin = view.hoveredRow

        #expect(cells.allSatisfy { $0 != nil })
        #expect(zip(cells, after).allSatisfy { $0 === $1 })
        #expect(hovered == 3)
        #expect(more?.isHidden == false)
        #expect(changed == "Member 3, Active")
        #expect(afterJoin == 3)
    }

    /// A member with a status message keeps Slack's one-line row (`channel-header/041`, `042`): the name centred on the
    /// row and no line under it; the status is the row's tooltip and VoiceOver reads it after the presence.
    @Test func memberRowsAreOneLineWithTheStatusSpoken() throws {
        let view = DetailsMembersView { _ in }
        let ava = DetailsMember(
            id: try UserId("@ava:example.org"), name: "Ava", avatar: .person("@ava:example.org"), presence: .online, status: "In a meeting")
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: [ava])]))

        _ = Self.shown(view, height: 300)
        let cell = try #require(view.table.view(atColumn: 0, row: try checkedRow(0, of: view.table.numberOfRows, "the member table"), makeIfNecessary: false))
        cell.layoutSubtreeIfNeeded()
        let shown = cell.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
        let name = try #require(shown.first { $0.attributedStringValue.string.hasPrefix("Ava") })

        #expect(shown.count == 1, "\(shown.map(\.stringValue))")
        #expect(!shown.contains { $0.stringValue.contains("In a meeting") })
        #expect(abs(name.frame.midY - cell.bounds.midY) <= 1, "\(name.frame) in \(cell.bounds)")
        #expect(cell.toolTip == "In a meeting")
        #expect(Self.spoken(cell) == "Ava, Active, In a meeting")
        #expect(!cell.isAccessibilityElement() && cell.accessibilityLabel() == nil)
    }

    /// A list of 100 loaded members with more to come asks for the next page once, when a row within the paging margin
    /// of its end appears, and again once the next page is shown and its end appears; a list with nothing more never
    /// asks.
    @Test func membersTabAsksForTheNextPageNearItsEnd() throws {
        let view = DetailsMembersView { _ in }
        var asks = 0
        view.onNearEnd = { asks += 1 }
        view.show(try Self.content(members: 100, more: true))
        _ = Self.shown(view, height: 400)
        let atTop = asks

        view.table.scrollRowToVisible(view.rows.count - 1)
        view.table.layoutSubtreeIfNeeded()
        let atEnd = asks
        view.table.scrollRowToVisible(view.rows.count - 2)
        view.table.layoutSubtreeIfNeeded()
        let sameEnd = asks
        view.show(try Self.content(members: 200, more: true))
        view.table.layoutSubtreeIfNeeded()
        view.table.scrollRowToVisible(view.rows.count - 1)
        view.table.layoutSubtreeIfNeeded()
        let nextEnd = asks
        view.show(try Self.content(members: 250, more: false))
        view.table.layoutSubtreeIfNeeded()
        view.table.scrollRowToVisible(view.rows.count - 1)
        view.table.layoutSubtreeIfNeeded()
        let complete = asks

        #expect(atTop == 0)
        #expect(atEnd == 1)
        #expect(sameEnd == 1)
        #expect(nextEnd == 2)
        #expect(complete == 2)
    }

    /// A member whose member event names an avatar gets its photo in place of the monogram, asked for once at the row's
    /// 36 pt crop and released when the row leaves the table; a member without one keeps the monogram and asks nothing.
    @Test func memberRowsShowTheirPhotos() throws {
        let photos = try DeliveringAvatars()
        let view = DetailsMembersView { _ in }
        view.avatars = photos
        let uri = try MxcUri("mxc://example.org/ben")
        let ben = DetailsMember(id: try UserId("@ben:example.org"), name: "Ben", avatar: .person("@ben:example.org"), photo: uri)
        let ivy = DetailsMember(id: try UserId("@ivy:example.org"), name: "Ivy", avatar: .person("@ivy:example.org"))
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: [ben, ivy])]))

        _ = Self.shown(view, height: 400)
        let faces = (0...1).map { row in
            view.table.view(atColumn: 0, row: row, makeIfNecessary: false).flatMap(Self.avatar(in:))?.content
        }
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: []))
        view.table.layoutSubtreeIfNeeded()

        #expect(photos.asked.map(\.uri) == [uri])
        #expect(photos.asked.first.map { $0.pixels >= 36 } == true)
        #expect(faces.first == .photo(photos.image))
        #expect(faces.last == .person("@ivy:example.org"))
        #expect(photos.released.count == 1)
    }

    /// The first avatar under `view`, at any depth: a member row places it in the shared row's face.
    static func avatar(in view: NSView) -> AvatarView? {
        view.subviews.lazy.compactMap { ($0 as? AvatarView) ?? avatar(in: $0) }.first
    }

    /// Ending the tab (the sheet closing) releases every photo subscription its rows hold, each once, though the table
    /// reports no row removed; ending it again releases nothing more.
    @Test func endingTheTabReleasesEveryRowsPhoto() throws {
        let photos = try DeliveringAvatars()
        let view = DetailsMembersView { _ in }
        view.avatars = photos
        let members = try (0..<3).map { index in
            DetailsMember(
                id: try UserId("@p\(index):example.org"), name: "P\(index)", avatar: .person("@p\(index):example.org"),
                photo: try MxcUri("mxc://example.org/p\(index)"))
        }
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: members)]))
        let window = Self.shown(view, height: 400)
        let held = view.photoSubscriptions

        view.releasePhotos()
        let afterEnd = view.photoSubscriptions
        view.releasePhotos()
        window.contentView = nil

        #expect(held == 3)
        #expect(photos.asked.count == 3)
        #expect(afterEnd == 0)
        #expect(Set(photos.released.map(\.value)) == [1, 2, 3])
        #expect(photos.released.count == 3)
    }
}

/// An avatar source that delivers one image at once to every subscription and records what was asked and released.
@MainActor
final class DeliveringAvatars: RoomAvatarImages {
    /// The image delivered.
    let image: CGImage
    /// The subscriptions asked for, in order.
    private(set) var asked: [(uri: MxcUri, pixels: Int)] = []
    /// The tokens released, in order.
    private(set) var released: [MediaInterestToken] = []

    /// A source delivering a one-pixel image.
    init() throws {
        image = try RoomListAvatarTests.image()
    }

    /// Records the ask and delivers the image.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        asked.append((uri, pixels))
        deliver(image)
        return MediaInterestToken(value: UInt64(asked.count))
    }

    /// Records the release.
    func release(_ token: MediaInterestToken) {
        released.append(token)
    }
}
