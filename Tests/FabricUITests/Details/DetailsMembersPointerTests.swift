import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import Testing

@testable import FabricUI
import FabricTestScratchTesting

/// The Members tab answers the pointer and the keyboard as Slack's member list does (the audit's batch B15; DESIGN
/// 3.13.5, 3.13.18 and the lead's rules of 2026-11-13): the member row under the pointer, and only it, draws the
/// `rowHover` plate and its ⋯ with the pointing hand, the plate leaves with the pointer, a scroll under a still pointer
/// moves it to the row now under it, the row the keyboard selected in the focused list draws the plate and its ⋯, a
/// right-click on a member and its ⋯ open the member menu for that member, and a verified member's seal carries its
/// tooltip.
///
/// The tab sits in a flipped window, as the app's is; the pointer moves by `PointerPath`, which hands the tab's tracking
/// area the events AppKit would. What is read is the drawn row (its pixels) and the window's own hit test, never a flag
/// the test set; no menu is popped up.
@MainActor
@Suite(.serialized)
struct DetailsMembersPointerTests {
    /// A flipped view, as the app's window content is.
    final class Flipped: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    /// Joined members "Member n" (the third verified), then one invited person.
    static func content(members count: Int) throws -> DetailsMembersContent {
        let members = try (0..<count).map { index in
            DetailsMember(
                id: try UserId("@m\(index):example.org"), name: "Member \(index)", avatar: .person("@m\(index):example.org"),
                isVerified: index == 2)
        }
        let invited = [DetailsMember(id: try UserId("@i0:example.org"), name: "Invitee", avatar: .person("@i0:example.org"))]
        return DetailsMembersContent(
            addPeople: true, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: members), DetailsMemberGroup(kind: .invited, members: invited)])
    }

    /// The tab showing `members` members in a flipped, light window `height` tall, with the hand it shows recorded.
    static func shown(
        members: Int, height: CGFloat = 600, command: @escaping @MainActor (DetailsCommand) -> Void = { _ in }
    ) throws -> (window: NSWindow, view: DetailsMembersView, record: ShapeRecord) {
        let record = ShapeRecord()
        let view = DetailsMembersView(command: command)
        view.cursor.show = { record.shown.append($0) }
        view.show(try Self.content(members: members))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = Flipped(frame: CGRect(x: 0, y: 0, width: 560, height: height))
        window.contentView = content
        view.frame = content.bounds
        content.addSubview(view)
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.table.layoutSubtreeIfNeeded()
        return (window, view, record)
    }

    /// The middle of row `row`, in window coordinates.
    static func middle(ofRow row: Int, in view: DetailsMembersView) -> CGPoint {
        let rect = view.table.rect(ofRow: row)
        return view.table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    /// Whether row `row` draws the `rowHover` plate: the pixel 4 pt inside the plate's leading edge (left of the avatar),
    /// drawn by the row's own view, has `rowHover`'s opacity within 2 of 255 and its dark ink (an 8-bit pixel this faint
    /// keeps one step of each channel, so its colour is read only as dark); a row at rest draws nothing there. False for
    /// a row not made.
    static func lit(_ row: Int, in view: DetailsMembersView) throws -> Bool {
        guard let rowView = view.table.rowView(atRow: row, makeIfNecessary: false) else {
            return false
        }
        let bitmap = try #require(rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds))
        rowView.cacheDisplay(in: rowView.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rowView.bounds.width
        guard let drawn = bitmap.colorAt(x: Int(16 * scale), y: Int(rowView.bounds.midY * scale))?.usingColorSpace(.sRGB),
            let plate = FabricColor.resolved(.rowHover, in: DesignAppearance(rowView.effectiveAppearance)).color.usingColorSpace(.sRGB)
        else {
            return false
        }
        // The row is clear at rest: the plate is the only ink there.
        return drawn.alphaComponent > 0.5 / 255 && abs(drawn.alphaComponent - plate.alphaComponent) <= 2 / 255
            && [drawn.redComponent, drawn.greenComponent, drawn.blueComponent].allSatisfy { $0 < 0.3 }
    }

    /// The opacity of row `row`'s plate where `lit(_:in:)` reads it, nil for a row not made.
    static func plateOpacity(_ row: Int, in view: DetailsMembersView) throws -> CGFloat? {
        guard let rowView = view.table.rowView(atRow: row, makeIfNecessary: false) else {
            return nil
        }
        let bitmap = try #require(rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds))
        rowView.cacheDisplay(in: rowView.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rowView.bounds.width
        return bitmap.colorAt(x: Int(16 * scale), y: Int(rowView.bounds.midY * scale))?.usingColorSpace(.sRGB)?.alphaComponent
    }

    /// Ledger B-83: a press on a member's picture or name, delivered to the view the window's hit test finds there as a
    /// real click is, holds the row in the pressed fill, darker than the hover's, and that view takes an inactive
    /// window's first click; the release over the row opens that member, once per press.
    @Test func aPressOnAMembersPictureOrNameHoldsTheRowAndOpensIt() throws {
        // Arrange
        var sent: [DetailsCommand] = []
        let shown = try Self.shown(members: 6) { sent.append($0) }
        let view = shown.view
        let path = PointerPath(window: shown.window)
        let content = try #require(shown.window.contentView)
        let rect = view.table.rect(ofRow: 3)
        let picture = CGPoint(x: rect.minX + DetailsMetrics.sideInset + DetailsMemberRowMetrics.picture / 2, y: rect.midY)
        let name = CGPoint(x: picture.x + DetailsMemberRowMetrics.picture / 2 + DetailsMemberRowMetrics.gutter + 12, y: rect.midY)
        let appearance = DesignAppearance(shown.window.effectiveAppearance)
        let pressedOpacity = try #require(FabricColor.resolved(.rowPressed, in: appearance).color.usingColorSpace(.sRGB)).alphaComponent
        var readings: [(takesFirstClick: Bool, held: CGFloat?, hovered: CGFloat?)] = []

        // Act
        for spot in [picture, name] {
            let point = view.table.convert(spot, to: nil)
            path.move(to: point)
            let hovered = try Self.plateOpacity(3, in: view)
            let hit = try #require(content.hitTest(content.convert(point, from: nil)))
            let down = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: shown.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            let up = try #require(NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: shown.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0))
            let takes = hit.acceptsFirstMouse(for: down)
            hit.mouseDown(with: down)
            let held = try Self.plateOpacity(3, in: view)
            hit.mouseUp(with: up)
            readings.append((takes, held, hovered))
        }
        shown.window.close()

        // Assert
        for reading in readings {
            #expect(reading.takesFirstClick, "the view under the pointer refuses the first click")
            let held = try #require(reading.held)
            #expect(abs(held - pressedOpacity) <= 2 / 255, "the held row's fill \(held), the pressed fill \(pressedOpacity), hover \(String(describing: reading.hovered))")
        }
        #expect(sent == [.member(try UserId("@m1:example.org")), .member(try UserId("@m1:example.org"))], "\(sent)")
    }

    /// Ledger C-110: a request's reason was cut after about 150 pt beside Approve and Decline. The row grows to hold the
    /// reason wrapped, up to three lines, every word of a two-line reason inside the label's frame, and a
    /// request with no reason keeps the standard 60 pt.
    @Test func aRequestsReasonShowsWholeOnLinesOfItsOwn() throws {
        // Arrange
        let reason = "I run the quarterly review and need the notes. Thank you."
        let asking = [
            DetailsMember(
                id: try UserId("@river:example.org"), name: "River Stone", avatar: .person("@river:example.org"),
                answers: DetailsRequestAnswers(approve: true, decline: true), request: .init(reason: reason, time: "9:41 AM")),
            DetailsMember(
                id: try UserId("@sam:example.org"), name: "Sam Lake", avatar: .person("@sam:example.org"),
                answers: DetailsRequestAnswers(approve: true, decline: true), request: .init(reason: nil, time: "9:42 AM")),
        ]
        let view = DetailsMembersView { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: CGRect(x: 0, y: 0, width: 560, height: 600))
        window.contentView = content
        view.frame = content.bounds
        content.addSubview(view)

        // Act
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .askedToJoin, members: asking)]))
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        let rows = view.rows.indices.filter { if case .member = view.rows[$0] { true } else { false } }
        let heights = rows.map { view.table.rect(ofRow: $0).height }
        let cell = try #require(rows.first.flatMap { view.table.view(atColumn: 0, row: $0, makeIfNecessary: true) })
        cell.layoutSubtreeIfNeeded()
        let label = try #require(Self.descendants(of: cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == reason })
        let needed = try #require(label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: .greatestFiniteMagnitude)))
        window.close()

        // Assert
        #expect(heights.count == 2 && heights[0] > DetailsMetrics.memberRow && heights[1] == DetailsMetrics.memberRow, "\(heights)")
        #expect(needed.height <= label.frame.height + 0.5, "the reason needs \(needed.height) pt at \(label.frame.width) pt, its label is \(label.frame.height) pt")
        #expect(label.frame.height > 20 && label.frame.maxY <= cell.bounds.height, "the reason \(label.frame) wraps inside its row \(cell.bounds)")
    }

    /// C-112: a request shown before the room's rules are known has no Approve or Decline and its reason fits one line;
    /// when the answers arrive the row takes them in place, its reason now wraps beside them, and the row grows to hold
    /// every word (the design render showed "I'm taking over the heade…" in a 60 pt row).
    @Test func aRequestRowGrowsWhenItsAnswersArriveInPlace() throws {
        // Arrange
        let reason = "I'm taking over the header capsules from Ben."
        let sam = try UserId("@sam:example.org")
        func content(_ answers: DetailsRequestAnswers) -> DetailsMembersContent {
            let asking = DetailsMember(id: sam, name: "Sam Lake", avatar: .person(sam.rawValue), answers: answers, request: .init(reason: reason, time: "10:00 AM"))
            return DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .askedToJoin, members: [asking])])
        }
        let view = DetailsMembersView { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 580, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content0 = Flipped(frame: CGRect(x: 0, y: 0, width: 580, height: 600))
        window.contentView = content0
        view.frame = content0.bounds
        content0.addSubview(view)
        view.show(content(.none))
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        let row = try #require(view.rows.indices.first { if case .member = view.rows[$0] { true } else { false } })
        let before = view.table.rect(ofRow: row).height

        // Act
        view.show(content(DetailsRequestAnswers(approve: true, decline: true)))
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        let after = view.table.rect(ofRow: row).height
        let cell = try #require(view.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        cell.layoutSubtreeIfNeeded()
        let label = try #require(Self.descendants(of: cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == reason })
        let needed = try #require(label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: .greatestFiniteMagnitude)))
        window.close()

        // Assert
        #expect(before == DetailsMetrics.memberRow, "\(before)")
        #expect(after > before, "the row stayed \(after) pt once Approve and Decline took their room")
        #expect(needed.height <= label.frame.height + 0.5, "the reason needs \(needed.height) pt at \(label.frame.width) pt, its label is \(label.frame.height) pt")
    }

    /// A member's ⋯ opens the member menu as the window's menu card under it, through the view's own presenter (no test
    /// recorder), as every menu of the window opens; the AppKit pop-up it used showed nothing in a window that is not the
    /// active app's (2026-11-27).
    @Test func aMembersMoreOpensTheMemberMenuAsACard() throws {
        // Arrange
        let member = DetailsMember(id: try UserId("@river:example.org"), name: "River Stone", avatar: .person("@river:example.org"))
        let view = DetailsMembersView { _ in }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy User ID", action: nil, keyEquivalent: "")
        view.memberMenu = { _ in menu }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: CGRect(x: 0, y: 0, width: 560, height: 600))
        window.contentView = content
        view.frame = content.bounds
        content.addSubview(view)
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: [member])]))
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        let row = try #require(view.rows.indices.first { if case .member = view.rows[$0] { true } else { false } })
        let cell = try #require(Self.cell(row, in: view))
        cell.layoutSubtreeIfNeeded()

        // Act
        cell.more.performClick(nil)
        let card = MenuCard.showing(in: window)
        let shown = card?.isShown
        card?.close(.cancelled)
        window.close()

        // Assert
        #expect(shown == true, "no menu card in the window after the ⋯")
    }

    /// The rows of `view` that draw the plate.
    static func litRows(_ view: DetailsMembersView) throws -> [Int] {
        try view.rows.indices.filter { try lit($0, in: view) }
    }

    /// The member cell of row `row`, made if needed.
    static func cell(_ row: Int, in view: DetailsMembersView) -> DetailsMemberCell? {
        view.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? DetailsMemberCell
    }

    /// The menu a right-click at `point` (window coordinates) opens: the window's hit test there, then the first view from
    /// it outward whose `menu(for:)` answers one, as the right mouse-down travels the responder chain.
    static func rightClickMenu(at point: CGPoint, in window: NSWindow) throws -> NSMenu? {
        let content = try #require(window.contentView)
        let hit = try #require(content.hitTest(point))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        let chain = ([content] + descendants(of: content)).filter { hit.isDescendant(of: $0) }
        let outward = chain.sorted { inner, outer in inner.isDescendant(of: outer) && inner !== outer }
        for view in outward {
            if let menu = view.menu(for: event) {
                return menu
            }
        }
        return nil
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// In both orders AppKit may send exits and enters: the member row under the pointer, and only it, draws the plate
    /// and its ⋯ with the pointing hand; over the group header nothing is lit and the arrow is back; moving on to another
    /// member takes the plate and the ⋯ off the first; leaving the tab takes everything away. VoiceOver reads each row the
    /// same throughout.
    @Test(arguments: PointerPath.Order.allCases)
    func memberRowsLightOnlyUnderThePointer(order: PointerPath.Order) throws {
        // Arrange
        let shown = try Self.shown(members: 6)
        let view = shown.view
        let path = PointerPath(window: shown.window, order: order)
        let spokenBefore = (1..<10).map { Self.cell($0, in: view).map(DetailsMembersViewTests.spoken) }

        // Act
        path.move(to: Self.middle(ofRow: 3, in: view))
        let onThree = try Self.litRows(view)
        let moreOnThree = (1..<10).filter { Self.cell($0, in: view)?.more.isHidden == false }
        path.move(to: Self.middle(ofRow: 5, in: view))
        let onFive = try Self.litRows(view)
        let moreOnFive = (1..<10).filter { Self.cell($0, in: view)?.more.isHidden == false }
        let spokenHovered = (1..<10).map { Self.cell($0, in: view).map(DetailsMembersViewTests.spoken) }
        path.move(to: Self.middle(ofRow: 8, in: view))
        let onHeader = try Self.litRows(view)
        path.move(to: CGPoint(x: -20, y: -20))
        let outside = try Self.litRows(view)
        let moreOutside = (1..<10).filter { Self.cell($0, in: view)?.more.isHidden == false }
        shown.window.close()

        // Assert
        #expect(try checked(8, of: view.rows, "the member list's rows") == .header(.invited, count: 1))
        #expect(onThree == [3])
        #expect(moreOnThree == [3])
        #expect(onFive == [5])
        #expect(moreOnFive == [5])
        #expect(onHeader.isEmpty)
        #expect(outside.isEmpty)
        #expect(moreOutside.isEmpty)
        #expect(shown.record.shown == [.pointingHand, .arrow], "\(shown.record.shown)")
        #expect(spokenHovered == spokenBefore)
    }

    /// Scrolling through many people uses a small set of native rows and cells. Each recycled
    /// control must read and open the person it now displays, never the person who scrolled away.
    @Test func scrollingReusesRowsAndRoutesActionsToTheDisplayedMember() throws {
        // Arrange
        var sent: [DetailsCommand] = []
        let shown = try Self.shown(members: 180, height: 400) { sent.append($0) }
        defer { shown.window.close() }
        let view = shown.view
        let clip = view.scrollView.contentView
        var cells: Set<ObjectIdentifier> = []
        var backgrounds: Set<ObjectIdentifier> = []
        var expected: [DetailsCommand] = []
        var labels: [Bool] = []
        var builtAnswers = false

        // Act
        for index in stride(from: 8, through: 152, by: 4) {
            clip.scroll(to: CGPoint(x: 0, y: view.table.rect(ofRow: index).minY))
            view.scrollView.reflectScrolledClipView(clip)
            view.table.layoutSubtreeIfNeeded()
            let row = index + 1
            let background = try #require(view.table.rowView(atRow: row, makeIfNecessary: true))
            let cell = try #require(Self.cell(row, in: view))
            guard case .member(let member) = view.rows[row] else { continue }
            cells.insert(ObjectIdentifier(cell))
            backgrounds.insert(ObjectIdentifier(background))
            labels.append(cell.member.id == member.id && cell.spoken.contains(member.name))
            builtAnswers = builtAnswers || !cell.requestButtons.subviews.isEmpty
            expected.append(.member(member.id))
            _ = cell.pressTarget.accessibilityPerformPress()
        }

        // Assert
        #expect(expected.count > 30)
        #expect(sent == expected)
        #expect(labels.allSatisfy { $0 })
        #expect(!builtAnswers)
        #expect(cells.count < expected.count / 2)
        #expect(backgrounds.count < expected.count / 2)
    }

    /// The pointer resting over a member while the list scrolls under it: after the scroll the row now under the pointer
    /// is the one lit, and the one that left it is not.
    @Test func scrollingUnderAStillPointerLightsTheRowNowUnderIt() throws {
        // Arrange
        let shown = try Self.shown(members: 40, height: 400)
        let view = shown.view
        let path = PointerPath(window: shown.window)
        let pointer = Self.middle(ofRow: 4, in: view)
        path.move(to: pointer)
        let before = try Self.litRows(view)

        // Act
        let clip = view.scrollView.contentView
        clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + view.table.rect(ofRow: 3).height * 3))
        view.scrollView.reflectScrolledClipView(clip)
        view.table.layoutSubtreeIfNeeded()
        let under = view.table.row(at: view.table.convert(pointer, from: nil))
        let after = try Self.litRows(view)
        shown.window.close()

        // Assert
        #expect(before == [4])
        #expect(under == 7)
        #expect(after == [under])
    }

    /// With the list focused, the row the keyboard selected draws the plate and shows its ⋯, as a hovered row does
    /// (3.13.18); the same row selected in a list without focus draws neither, and moving the selection moves both. AppKit
    /// marks the rows emphasized while the table is the key window's first responder; this window is never key, so the
    /// test marks them as AppKit would.
    @Test func theKeyboardSelectedRowDrawsThePlateAndItsMore() throws {
        // Arrange
        let shown = try Self.shown(members: 6)
        let view = shown.view
        view.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        let unfocused = (lit: try Self.litRows(view), more: Self.cell(2, in: view)?.more.isHidden)

        // Act
        view.table.enumerateAvailableRowViews { rowView, _ in rowView.isEmphasized = true }
        view.table.layoutSubtreeIfNeeded()
        let focused = (lit: try Self.litRows(view), more: (1..<10).filter { Self.cell($0, in: view)?.more.isHidden == false })
        view.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
        view.table.layoutSubtreeIfNeeded()
        let moved = (lit: try Self.litRows(view), more: (1..<10).filter { Self.cell($0, in: view)?.more.isHidden == false })
        shown.window.close()

        // Assert
        #expect(unfocused.lit.isEmpty && unfocused.more == true)
        #expect(focused.lit == [2] && focused.more == [2])
        #expect(moved.lit == [4] && moved.more == [4])
    }

    /// A right-click on a member, through the window's own hit test, opens the member menu built for that member, and
    /// none on a group header; the hovered row's ⋯, reached the same way, shows the same member's menu under itself; with
    /// no menu offered the ⋯ opens the person page.
    @Test func aRightClickAndTheMoreOpenTheMenuOfThatMember() throws {
        // Arrange
        let shown = try Self.shown(members: 6)
        let view = shown.view
        var asked: [UserId] = []
        view.memberMenu = { user in
            asked.append(user)
            let menu = NSMenu()
            menu.addItem(withTitle: user.rawValue, action: nil, keyEquivalent: "")
            return menu
        }
        var presented: [(menu: NSMenu, view: NSView)] = []
        view.present = { menu, _, under in presented.append((menu, under)) }
        let path = PointerPath(window: shown.window)

        // Act
        let onName = try Self.rightClickMenu(at: Self.middle(ofRow: 3, in: view), in: shown.window)
        let onHeader = try Self.rightClickMenu(at: Self.middle(ofRow: 8, in: view), in: shown.window)
        path.move(to: Self.middle(ofRow: 4, in: view))
        let more = try #require(Self.cell(4, in: view)?.more)
        let moreHit = path.press(at: more.convert(CGPoint(x: more.bounds.midX, y: more.bounds.midY), to: nil))
        var sent: [DetailsCommand] = []
        let plain = DetailsMembersView { sent.append($0) }
        plain.show(try Self.content(members: 6))
        let plainWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        plainWindow.isReleasedWhenClosed = false
        plainWindow.contentView = plain
        plain.layoutSubtreeIfNeeded()
        plain.showHover(atRow: 4)
        let plainCell = plain.table.view(atColumn: 0, row: try checkedRow(4, of: plain.table.numberOfRows, "the member table"), makeIfNecessary: true) as? DetailsMemberCell
        plainCell?.layoutSubtreeIfNeeded()
        plainCell?.more.performClick(nil)
        shown.window.close()
        plainWindow.close()

        // Assert
        #expect(onName?.items.map(\.title) == ["@m1:example.org"], "row 3 is the second member")
        #expect(onHeader == nil)
        #expect(moreHit === more)
        #expect(presented.map { $0.menu.items.map(\.title) } == [["@m2:example.org"]])
        #expect(presented.first?.view === more)
        #expect(asked.map(\.rawValue) == ["@m1:example.org", "@m2:example.org"], "\(asked)")
        #expect(sent == [.member(try UserId("@m2:example.org"))])
    }

    /// A verified member's seal carries "Member 2 is verified" over exactly where the seal draws (the pixels that differ
    /// from the same member's row unverified); another member has no such area.
    @Test func aVerifiedMembersSealCarriesItsTooltipWhereItDraws() throws {
        // Arrange
        let shown = try Self.shown(members: 6)
        let view = shown.view
        let verified = try #require(Self.cell(4, in: view))
        let other = try #require(Self.cell(5, in: view))
        let shownMember = verified.member
        let plain = DetailsMemberCell(
            member: DetailsMember(
                id: shownMember.id, name: shownMember.name, avatar: shownMember.avatar, photo: shownMember.photo, isYou: shownMember.isYou, isVerified: false,
                presence: shownMember.presence, status: shownMember.status, role: shownMember.role, answers: shownMember.answers)
        ) {}
        plain.frame = CGRect(origin: .zero, size: verified.bounds.size)
        shown.window.contentView?.addSubview(plain)
        for cell in [verified, other, plain] {
            cell.layoutSubtreeIfNeeded()
        }

        // Act
        let drawn = try Self.pixels(of: verified)
        let unverified = try Self.pixels(of: plain)
        let seal = zip(drawn.points, zip(drawn.colours, unverified.colours)).compactMap { point, pair in pair.0 == pair.1 ? nil : point }
        plain.removeFromSuperview()
        shown.window.close()

        // Assert
        #expect(verified.sealTip.toolTip == L10n.trustPersonVerified(name: UserText("Member 2")))
        #expect(!verified.sealTip.isHidden)
        #expect(!seal.isEmpty, "the seal draws")
        #expect(seal.allSatisfy { verified.sealTip.frame.insetBy(dx: -1, dy: -1).contains($0) }, "seal ink outside \(verified.sealTip.frame): \(seal.prefix(4))")
        #expect(other.sealTip.toolTip == nil && other.sealTip.isHidden)
    }

    /// Every pixel `view` draws, with its point (top-left coordinates, in points) and its 8-bit RGBA.
    static func pixels(of view: NSView) throws -> (points: [CGPoint], colours: [[Int]]) {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        var points: [CGPoint] = []
        var colours: [[Int]] = []
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                let colour = bitmap.colorAt(x: x, y: y)
                colours.append([colour?.redComponent, colour?.greenComponent, colour?.blueComponent, colour?.alphaComponent].map { Int((($0 ?? 0) * 255).rounded()) })
                let top = (CGFloat(y) + 0.5) / scale
                points.append(CGPoint(x: (CGFloat(x) + 0.5) / scale, y: view.isFlipped ? top : view.bounds.height - top))
            }
        }
        return (points, colours)
    }


    /// Records the titles of the menu items chosen.
    final class Chosen: NSObject {
        /// The titles, in order.
        var titles: [String] = []

        /// An item was chosen.
        @objc func choose(_ sender: NSMenuItem) {
            titles.append(sender.title)
        }
    }

    /// A member menu for `user` like the window's: Message, a separator and Role › with Admin and Member, choosing into
    /// `chosen`.
    static func menu(for user: UserId, into chosen: Chosen) -> NSMenu {
        let menu = NSMenu()
        let message = NSMenuItem(title: "Message \(user.rawValue)", action: #selector(Chosen.choose(_:)), keyEquivalent: "")
        message.target = chosen
        menu.addItem(message)
        menu.addItem(.separator())
        let roles = NSMenu()
        for title in ["Admin", "Member"] {
            let item = NSMenuItem(title: title, action: #selector(Chosen.choose(_:)), keyEquivalent: "")
            item.target = chosen
            roles.addItem(item)
        }
        let role = NSMenuItem(title: "Role", action: nil, keyEquivalent: "")
        role.submenu = roles
        menu.addItem(role)
        return menu
    }

    /// A key-down of `characters` with `modifiers` in `window`, as the keyboard delivers it to the focused list.
    static func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// With a member selected in the focused list, Control-Return and the menu key, handed to the list as the keyboard
    /// hands them, open that member's menu under the row's ⋯; plain Return still opens the person page.
    @Test func controlReturnAndTheMenuKeyOpenTheSelectedMembersMenu() throws {
        // Arrange
        let shown = try Self.shown(members: 6)
        var sent: [DetailsCommand] = []
        let view = DetailsMembersView { sent.append($0) }
        view.show(try Self.content(members: 6))
        view.frame = shown.view.frame
        shown.window.contentView?.replaceSubview(shown.view, with: view)
        view.layoutSubtreeIfNeeded()
        let chosen = Chosen()
        view.memberMenu = { Self.menu(for: $0, into: chosen) }
        var presented: [(menu: NSMenu, view: NSView)] = []
        view.present = { menu, _, under in presented.append((menu, under)) }

        // Act
        view.table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        view.table.enumerateAvailableRowViews { rowView, _ in rowView.isEmphasized = true }
        view.table.keyDown(with: try Self.key("\r", code: 36, modifiers: [.control], in: shown.window))
        let more = Self.cell(3, in: view)?.more
        view.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
        view.table.keyDown(with: try Self.key(String(Character(UnicodeScalar(NSMenuFunctionKey)!)), code: 110, in: shown.window))
        view.table.keyDown(with: try Self.key("\r", code: 36, in: shown.window))
        shown.window.close()

        // Assert
        #expect(presented.map { $0.menu.items.first?.title } == ["Message @m1:example.org", "Message @m2:example.org"])
        #expect(presented.first?.view === more && more?.isHidden == false)
        #expect(sent == [.member(try UserId("@m2:example.org"))])
    }

    /// Each member row offers its menu's items to VoiceOver as actions, a submenu's items named after it ("Role, Admin");
    /// performing one chooses that item; the row's name and role stay what they were.
    @Test func eachMemberRowOffersItsMenuAsVoiceOverActions() throws {
        // Arrange
        let shown = try Self.shown(members: 6)
        let view = shown.view
        let chosen = Chosen()
        view.memberMenu = { Self.menu(for: $0, into: chosen) }
        let cell = try #require(Self.cell(3, in: view))
        let target = try #require(cell.subviews.compactMap { $0 as? RowPressTarget }.first)

        // Act
        let actions = target.accessibilityCustomActions() ?? []
        let performed = actions.first { $0.name == "Role, Admin" }?.handler?()
        shown.window.close()

        // Assert
        #expect(actions.map(\.name) == ["Message @m1:example.org", "Role, Admin", "Role, Member"])
        #expect(performed == true)
        #expect(chosen.titles == ["Admin"])
        #expect(target.accessibilityRole() == .cell && target.accessibilityLabel()?.hasPrefix("Member 1") == true)
    }
}
