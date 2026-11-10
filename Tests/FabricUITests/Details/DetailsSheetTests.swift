import AppKit
import FabricCore
import FabricStore
import FabricStrings
import FabricUI
import Testing

/// The details sheet, its cards and the profile panel (DESIGN.md 3.13.2, 3.13.3) as views: the sheet's size and fixed
/// header, the card row forms, the Members tab's place and count, the group's pills, and the panel's geometry.
@MainActor
@Suite(.serialized)
struct DetailsSheetTests {
    /// A room's sheet with the given parts and enough cards to scroll in a 640 pt sheet.
    static func roomContent(kind: DetailsSheetKind = .room(isPublic: false), members: DetailsMembersTab? = DetailsMembersTab(count: 24, requests: 3))
        -> DetailsSheetContent
    {
        let rows: [DetailsRow] = (0..<4).map { .label(DetailsLabelRow(label: "Label \($0)", value: "Value \($0)")) }
        return DetailsSheetContent(
            title: "Design Review", kind: kind, notEncrypted: false, star: .off, notifications: .defaultLevel(.mentionsAndKeywords), members: members,
            settings: .plain, about: Array(repeating: DetailsCard(rows: rows), count: 4))
    }

    /// The sheet's window is Slack's channel details modal's 580 pt wide and min(640 pt, the window's height minus
    /// 80 pt) tall, at least 400 pt; it has no visible title or window buttons, since it is attached as a sheet.
    @Test func detailsSheetIsWindowModalAndFiveHundredEightyWide() {
        // Arrange
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }

        // Act
        let tall = sheet.makeWindow(windowHeight: 900)
        let middle = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }.makeWindow(windowHeight: 600)
        let short = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }.makeWindow(windowHeight: 300)

        // Assert
        #expect(tall.frame.size == CGSize(width: 580, height: 640))
        #expect(tall.contentView?.frame.size == CGSize(width: 580, height: 640))
        #expect(middle.frame.size == CGSize(width: 580, height: 520))
        #expect(short.frame.size == CGSize(width: 580, height: 400))
        #expect(tall.titleVisibility == .hidden)
        #expect(tall.standardWindowButton(.closeButton).map(\.isHidden) ?? true)
        #expect(tall.contentViewController === sheet)
    }

    /// The header holds Slack's 61 pt title row, its 28 pt buttons and its 44 pt tab row; the About body starts under it,
    /// its first card 16 pt down and 28 pt in, and scrolls under the header, which does not move.
    @Test func detailsHeaderStaysWhileTheBodyScrolls() {
        // Arrange
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: 900)
        window.layoutIfNeeded()
        sheet.view.layoutSubtreeIfNeeded()
        let before = sheet.header.frame

        // Act
        sheet.aboutScroll.contentView.scroll(to: CGPoint(x: 0, y: 200))
        sheet.aboutScroll.reflectScrolledClipView(sheet.aboutScroll.contentView)
        sheet.view.layoutSubtreeIfNeeded()

        // Assert
        #expect(before == CGRect(x: 0, y: 0, width: 580, height: 133))
        #expect(sheet.header.frame == before)
        #expect(sheet.aboutScroll.frame.minY == 133)
        #expect(sheet.aboutScroll.documentVisibleRect.minY == 200)
        #expect(sheet.aboutCards.first?.frame.minY == 16)
        #expect(sheet.aboutCards.first?.frame.minX == 28)
    }

    /// Each row form takes Slack's channel details geometry (`channel-header/039`, `043`): a label row with the 48 pt
    /// avatar is 80 pt and one without is 76 pt (its label's 22 pt line over its value's, 16 pt above and below), each
    /// with the card's 1 pt line under it, and the card's edge is 1 pt over its first row, so a card of one label row is
    /// Slack's 78 pt;
    /// disclosure, static and action rows are 54 pt, a subtitle row 72 pt; a checkbox row is its Bold title's line over
    /// the checkbox and its sentence, 20 pt below; a select row is its label's line, 16 pt, the 36 pt box and 16 pt; text
    /// starts 20 pt in (after the avatar 80 pt in, after an action's glyph 53 pt in, a checkbox's sentence 45 pt in) and
    /// the link ends 20 pt from the trailing edge, centred on the label's line.
    @Test func detailsCardRowFormsFollowTheGeometry() throws {
        // Arrange
        let card = DetailsCard(rows: [
            .label(
                DetailsLabelRow(
                    label: "Name", value: "Design Review", avatar: .roomMonogram(roomID: "!r:example.org", name: "Design Review"),
                    link: DetailsLink(title: "Edit", command: .editName))),
            .label(DetailsLabelRow(label: "Topic", value: "Weekly critique")),
            .toggle(title: "Send Read Receipts", isOn: true, toggle: .readReceipts),
            .disclosure(DetailsDisclosureRow(symbol: .checkmarkShield, title: "Encrypted", command: .encryption)),
            .disclosure(DetailsDisclosureRow(symbol: .checkmarkShield, title: "Encrypted", subtitle: "Earlier messages may be shared", command: .encryption)),
            .staticValue(symbol: .shieldSlash, title: "Not encrypted", value: nil),
            .action(title: "Leave this Conversation", symbol: nil, isDestructive: true, command: .leave),
            .notificationLevel(title: "Notifications", level: .defaultLevel(.everyMessage), menu: DetailsNotificationMenu(implying: .defaultLevel(.everyMessage))),
        ])
        let view = DetailsCardView(card: card) { _ in }

        // Act
        view.frame = CGRect(x: 0, y: 0, width: 512, height: view.height(forWidth: 512))
        view.layoutSubtreeIfNeeded()
        view.rowViews.forEach { $0.layoutSubtreeIfNeeded() }
        let rows = view.rowViews

        // Assert
        let sentence = try #require(rows[2].detail)
        #expect(rows.map(\.frame.height) == [81, 77, rows[2].frame.height, 54, 72, 54, 54, 106])
        #expect(abs(rows[2].frame.height - (sentence.frame.maxY + 20)) <= 3)
        #expect(rows[0].title.frame.minX == 80)
        #expect(rows[1].title.frame.minX == 20)
        #expect(rows[3].title.frame.minX == 53)
        let link = try #require(rows[0].link)
        #expect(abs(link.frame.maxX - (512 - 20)) < 0.5)
        #expect(abs(link.frame.midY - rows[0].title.frame.midY - 2) <= 1, "Slack's Edit sits 2 pt under a link centred on the label")
        #expect(abs(rows[0].title.frame.midY - (16 + 11)) <= 1)
        let checkbox = try #require(rows[2].checkbox)
        #expect(checkbox.frame.minX == 20)
        #expect(sentence.frame.minX == 45)
        #expect(abs(checkbox.frame.midY - (16 + 22 + 11)) <= 1)
        let select = try #require(rows[7].select)
        #expect(select.frame == CGRect(x: 20, y: 16 + 22 + 16, width: 224, height: 36))
        #expect(select.choice == "Every Message")
        #expect(view.frame.height == 1 + rows.reduce(0) { $0 + $1.frame.height })
        let single = DetailsCardView(card: DetailsCard(rows: [.label(DetailsLabelRow(label: "Name", value: "sglab-launch-1007"))])) { _ in }
        #expect(single.height(forWidth: 512) == 78)
    }

    /// The Members tab is the second tab, after About and before Settings; its count is everyone the member list holds
    /// (asked to join, joined, invited), read through the production feed's rows, its groups in 3.13.5's order (Asked
    /// to Join, Joined, Invited), and while requests wait VoiceOver reads them; a space's sheet has no Members tab.
    @Test func membersTabIsSecondAndCountsEveryone() throws {
        // Arrange
        let facts = DetailsMemberFacts(own: DetailsMembersFeedTests.me, canInvite: true, capabilities: try DetailsMembersFeedTests.capabilities(users: [:]))
        let list = DetailsMembersFeedTests.output(
            [try DetailsMembersFeedTests.item("Ava", .join), try DetailsMembersFeedTests.item("Ben", .join), try DetailsMembersFeedTests.item("Ivy", .invite)],
            knocking: [try DetailsMembersFeedTests.item("Kim", .knock)])
        let members = DetailsMembersFeed.rows(of: list, facts: facts)
        let room = DetailsSheetController(
            content: Self.roomContent(members: DetailsMembersTab(count: members.count, requests: members.requests)), settings: nil) { _ in }
        let space = DetailsSheetController(content: Self.roomContent(kind: .space(.roomMonogram(roomID: "!s:example.org", name: "S")), members: nil), settings: nil) { _ in }

        // Act
        _ = room.view
        _ = space.view
        let tabs = room.header.tabButtons.map(\.tab)
        let membersLabel = room.header.tabButtons.first { $0.tab == .members }?.accessibilityLabel()

        // Assert
        #expect(tabs == [.about, .members, .settings])
        #expect(members.count == 4)
        #expect(members.requests == 1)
        #expect(membersLabel == "Members, 4, 1 asked to join")
        #expect(members.rows.first == .addPeople)
        let headers: [DetailsMemberGroupKind] = members.rows.compactMap { row in
            guard case .header(let kind, _) = row else {
                return nil
            }
            return kind
        }
        #expect(headers == [.askedToJoin, .joined, .invited])
        #expect(space.header.tabButtons.map(\.tab) == [.about, .settings])
    }

    /// A group's pills row holds the favourite and the notifications pills and nothing else: the Group kind has no call
    /// (`voip_events.md` one-to-one calls only).
    @Test func groupsShowNoCallButton() {
        // Arrange
        let sheet = DetailsSheetController(
            content: Self.roomContent(kind: .group(.roomMonogram(roomID: "!g:example.org", name: "Trail Planning"))), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: 900)

        // Act
        window.layoutIfNeeded()
        sheet.view.layoutSubtreeIfNeeded()
        let pills = sheet.header.subviews.compactMap { $0 as? DetailsPillButton }.filter { !$0.isHidden }

        // Assert
        #expect(pills.map(\.symbol) == [.star, .bell])
        #expect(pills.allSatisfy { $0.frame.minY == 61 && $0.frame.height == 28 })
        #expect(pills.first?.frame.width == 40)
        #expect(!pills.contains { $0.symbol == .phone })
    }

    /// The profile panel follows Slack's profile pane: its header is the 44 pt title row with no edge; the photo is
    /// min(256 pt, the width less 86 pt) square, centred, 10 pt under the header, the name 16 pt under the photo at the
    /// pane's 14 pt inset.
    @Test func detailsGeometryMatchesSpec() {
        // Arrange
        let content = ProfileContent(
            context: .person("Alice Chen"), photo: .defaultAvatar(userID: "@alice:example.org"), name: "Alice Chen",
            userID: "@alice:example.org", isVerified: false, presence: .online, status: "In a meeting", localTime: nil, buttons: [.call(.menu(.enabled)), .overflow], cards: [])
        let wide = ProfilePanelController(content: content) { _ in }
        let narrow = ProfileBodyView(content: content, inset: 20) { _ in }

        // Act
        wide.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        wide.view.layoutSubtreeIfNeeded()
        wide.body.layoutSubtreeIfNeeded()
        narrow.frame = CGRect(x: 0, y: 0, width: 260, height: 800)
        narrow.layoutSubtreeIfNeeded()
        let photo = wide.body.subviews.first { $0.frame.width == $0.frame.height && $0.frame.width >= 150 }
        let narrowPhoto = narrow.subviews.first { $0.frame.width == $0.frame.height && $0.frame.width >= 150 }

        // Assert
        #expect(wide.scrollView.frame.minY == 44)
        #expect(abs(wide.titleLabel.frame.midY - 22) <= 1)
        #expect(photo?.frame.size == CGSize(width: 256, height: 256))
        #expect(photo?.frame.minY == 10)
        #expect(photo?.frame.midX == (wide.body.bounds.width / 2).rounded())
        #expect(abs(wide.body.name.frame.minY - (10 + 256 + 16)) < 0.5)
        #expect(wide.body.name.frame.minX == 14)
        #expect(narrowPhoto?.frame.width == 174)
    }

    /// The profile panel's body is as wide as its clip view through every change of the scroll view made without the
    /// panel laying out again, a change of scroller style or a narrower scroll view, so its cards keep equal side insets
    /// and its photo stays centred.
    @Test func profilePanelBodyFollowsItsClipView() {
        // Arrange
        let content = ProfileContent(
            context: .person("Alice Chen"), photo: .defaultAvatar(userID: "@alice:example.org"), name: "Alice Chen",
            userID: "@alice:example.org", isVerified: false, presence: nil, status: nil, localTime: nil, buttons: [.overflow], cards: [])
        let panel = ProfilePanelController(content: content) { _ in }
        panel.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        panel.view.layoutSubtreeIfNeeded()

        // Act
        panel.scrollView.scrollerStyle = .legacy
        let legacy = (clip: panel.scrollView.contentView.bounds.width, body: panel.body.frame.width)
        panel.scrollView.setFrameSize(CGSize(width: 320, height: panel.scrollView.frame.height))
        let narrow = (clip: panel.scrollView.contentView.bounds.width, body: panel.body.frame.width)

        // Assert
        #expect(legacy.body == legacy.clip)
        #expect(narrow.clip <= 320)
        #expect(narrow.body == narrow.clip)
    }

    /// The profile's call split button acts by segment, as the header's does: the call segment sends Call and the
    /// chevron only opens the call menu; disabled, both segments are; ringing, the call segment reads Join and the
    /// chevron is gone; the split shares the buttons row as Slack's profile buttons do, the square overflow after it.
    /// Ready and ringing alike, the call segment draws Slack's outlined headphones, 16 pt wide, as every call surface
    /// does, never SF's phone.
    @Test func profileCallSplitButtonActsBySegment() throws {
        // Arrange
        var commands: [DetailsCommand] = []
        var menus = 0
        let content = { (call: CallToolbarItem) in
            ProfileContent(
                context: .person("Alice Chen"), photo: .defaultAvatar(userID: "@alice:example.org"), name: "Alice Chen",
                userID: "@alice:example.org", isVerified: false, presence: nil, status: nil, localTime: nil, buttons: [.call(call), .overflow], cards: [])
        }
        let body = ProfileBodyView(content: content(.menu(.enabled)), inset: 20) { commands.append($0) }
        body.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        body.layoutSubtreeIfNeeded()
        let split = try #require(body.callSplit)
        split.onMenu = { _ in menus += 1 }
        let headphones = SlackGlyph.headphones.size(width: DetailsCallSplitButton.glyphWidth)

        // Act
        let ready = (symbol: split.call.symbol, glyph: split.call.drawnGlyph?.size)
        split.chevron.performClick(nil)
        let afterChevron = (commands: commands, menus: menus)
        split.call.performClick(nil)
        let afterCall = commands
        let width = (frame: split.frame.width, row: body.bounds.width - 2 * 20, chevron: split.chevron.frame.width)
        body.show(content(.menu(.disabled)))
        let disabled = body.callSplit.map { (call: $0.call.isEnabled, chevron: $0.chevron.isEnabled) }
        body.show(content(.join(JoinItem(purpose: .answer, enablement: .enabled))))
        let ringing = body.callSplit.map { (title: $0.call.label, chevronHidden: $0.chevron.isHidden, symbol: $0.call.symbol, glyph: $0.call.drawnGlyph?.size) }

        // Assert
        #expect(afterChevron.commands.isEmpty)
        #expect(afterChevron.menus == 1)
        #expect(afterCall == [.call])
        #expect(width.frame == (width.row - DetailsMetrics.overflowSide - DetailsMetrics.pillGap).rounded(.down))
        #expect(width.chevron == DetailsCallSplitButton.chevronWidth)
        #expect(disabled?.call == false)
        #expect(disabled?.chevron == false)
        #expect(ringing?.title == L10n.headerJoinCall())
        #expect(ringing?.chevronHidden == true)
        #expect(ringing?.symbol == .headphones)
        #expect(ringing?.glyph == headphones)
        #expect(ready.symbol == .headphones)
        #expect(ready.glyph == headphones)
    }
}
