import AppKit
import FabricComponents
import FabricCore
import FabricStore
import FabricStrings
import FabricTestViews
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

    @Test func updatingTheTopCardKeepsTheSpokenOrderAndDistinctEditActions() throws {
        func about(_ name: String) -> DetailsSheetContent {
            let cards = [
                DetailsCard(rows: [.label(DetailsLabelRow(label: "Room name", value: name, link: DetailsLink(title: "Edit", command: .editName)))]),
                DetailsCard(rows: [.label(DetailsLabelRow(label: "Topic", value: "Reviews", link: DetailsLink(title: "Edit", command: .editTopic)))]),
            ]
            return DetailsSheetContent(
                title: name, kind: .room(isPublic: false), notEncrypted: false, star: .off, notifications: .defaultLevel(.mentionsAndKeywords),
                members: nil, settings: .plain, about: cards, footnote: "!studio:example.org")
        }
        let sheet = DetailsSheetController(content: about("Studio"), settings: nil) { _ in }
        _ = sheet.view
        let document = try #require(sheet.aboutScroll.documentView)
        let topic = try #require(sheet.aboutCards.last)

        sheet.show(about("Design"))
        let links = sheet.aboutCards.flatMap(\.rowViews).compactMap(\.link)
        let views = document.subviews

        #expect(views.dropLast().elementsEqual(sheet.aboutCards, by: { $0 === $1 }))
        #expect(views.last?.subviews.contains(sheet.copyRoomID) == true)
        #expect(sheet.aboutCards.last === topic)
        #expect(links.map(\.title) == ["Edit", "Edit"])
        #expect(links.compactMap { $0.cell?.accessibilityLabel() } == ["Edit, Room name", "Edit, Topic"])
    }

    /// Shared conversation placeholders and resolved names take one compact slot and only real targets can open.
    @Test(arguments: [DetailsConversationRow.Style.pending, .shared, .unavailable], ComponentGalleryAppearance.allCases)
    func sharedConversationRowsKeepTheCompactPitch(style: DetailsConversationRow.Style, appearance: ComponentGalleryAppearance) throws {
        let room = try RoomId("!room:fabric.test")
        let title = style == .pending ? "" : style == .shared ? "Design Review" : L10n.detailsSharedRoomUnavailable()
        let row = DetailsRowView(row: .conversation(.init(
            name: title, lead: .picture(.roomMonogram(roomID: room.rawValue, name: title)), command: .openConversation(room), style: style))) { _ in }
        let size = CGSize(width: 300, height: row.height(forWidth: 300))

        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let skeleton = row.subviews.compactMap { $0 as? SkeletonView }.first
        let picture = row.subviews.compactMap { $0 as? AvatarView }.first

        #expect(bitmap.pixelsHigh == 56)
        #expect((skeleton != nil) == (style == .pending))
        #expect((picture?.frame.size == CGSize(width: 20, height: 20)) == (style == .shared))
        #expect((row.rowCommand == .openConversation(room)) == (style == .shared))
        #expect(row.title.isHidden == (style == .pending))
        #expect(!row.title.stringValue.contains(room.rawValue))
    }

    /// The star and the room ID's copy button show Slack's tooltips over them (B1-26, B1-31), the star keeping its
    /// favourite's name for VoiceOver.
    @Test func theStarAndCopyShowSlacksTooltipsAbove() {
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }

        _ = sheet.view

        #expect(sheet.header.favourite.slackTooltip == SlackTooltip(L10n.tooltipStarRoom(), placement: .above))
        #expect(sheet.header.favourite.accessibilityLabel() == L10n.detailsFavouriteAdd())
        #expect(sheet.copyRoomID.slackTooltip == SlackTooltip(L10n.detailsCopyRoomID(), placement: .above))
    }

    /// The header's notifications pill opens its levels as the sheet's menu card, as every menu of the window opens, also
    /// from VoiceOver's press: the AppKit pop-up it used showed nothing in a window that is not the active app's
    /// (2026-11-27).
    @Test func theNotificationsPillOpensItsLevelsAsACard() throws {
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: 900)
        window.layoutIfNeeded()

        let pressed = sheet.header.notifications.accessibilityPerformPress()
        let card = MenuCard.showing(in: window)
        let shown = card?.isShown
        card?.close(.cancelled)
        window.close()

        #expect(pressed)
        #expect(shown == true, "no menu card in the sheet after the press")
    }

    /// The centered details sheet reserves 41 points above and 28 below, up to 820 points tall.
    @Test func detailsSheetIsWindowModalAndFiveHundredEightyWide() {
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }

        let tall = sheet.makeWindow(windowHeight: 900)
        let middle = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }.makeWindow(windowHeight: 600)
        let short = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }.makeWindow(windowHeight: 300)

        #expect(tall.frame.size == CGSize(width: 580, height: 820))
        #expect(tall.contentView?.frame.size == CGSize(width: 580, height: 820))
        #expect(middle.frame.size == CGSize(width: 580, height: 531))
        #expect(short.frame.size == CGSize(width: 580, height: 400))
        #expect(tall.titleVisibility == .hidden)
        #expect(tall.standardWindowButton(.closeButton).map(\.isHidden) ?? true)
        #expect(tall.contentViewController === sheet)
    }

    /// Present the details sheet in its real centered host and resize it in both directions.
    @Test func theSheetFollowsItsWindowsHeight() {
        let parent = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        parent.isReleasedWhenClosed = false
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: parent.frame.height)
        sheet.follow(parent: parent)
        window.beginCentered(on: parent, orderFront: false)
        let openingHeight = parent.frame.height
        let opened = window.contentView?.frame.height

        parent.setFrame(CGRect(x: 0, y: 0, width: 760, height: 480), display: false)
        let shrunk = window.contentView?.frame.height
        parent.setFrame(CGRect(x: 0, y: 0, width: 760, height: 900), display: false)
        let grown = window.contentView?.frame.height
        window.dismissPresented(.cancel)
        window.close()
        parent.close()

        #expect(opened == openingHeight - 69)
        #expect(shrunk == 411, "\(String(describing: shrunk))")
        #expect(grown == 820, "\(String(describing: grown))")
    }

    /// The header holds Slack's 59.5 pt title row, its 28 pt buttons and its 40.25 pt tab row; the About body starts under it,
    /// its first card 16 pt down and 28 pt in, and scrolls under the header, which does not move.
    @Test func detailsHeaderStaysWhileTheBodyScrolls() {
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: 900)
        window.layoutIfNeeded()
        sheet.view.layoutSubtreeIfNeeded()
        let before = sheet.header.frame

        sheet.aboutScroll.contentView.scroll(to: CGPoint(x: 0, y: 200))
        sheet.aboutScroll.reflectScrolledClipView(sheet.aboutScroll.contentView)
        sheet.view.layoutSubtreeIfNeeded()

        #expect(before == CGRect(x: 0, y: 0, width: 580, height: 127.75))
        #expect(sheet.header.frame == before)
        #expect(sheet.aboutScroll.frame.minY == 127.75)
        #expect(sheet.aboutScroll.documentVisibleRect.minY == 200)
        #expect(sheet.aboutCards.first?.frame.minY == 16)
        #expect(sheet.aboutCards.first?.frame.minX == 28)
    }

    /// The card has a one-point edge and rule. Allow for the label's two-point text inset and
    /// measure the 22.5-point lines as well as the actual controls inside each row.
    @Test func detailsCardRowFormsFollowTheGeometry() throws {
        let card = DetailsCard(rows: [
            .label(
                DetailsLabelRow(
                    label: "Name", value: "Design Review", avatar: .roomMonogram(roomID: "!r:example.org", name: "Design Review"),
                    link: DetailsLink(title: "Edit", command: .editName))),
            .label(DetailsLabelRow(label: "Topic", value: "Weekly critique")),
            .toggle(title: "Send read receipts", isOn: true, toggle: .readReceipts),
            .disclosure(DetailsDisclosureRow(symbol: .checkmarkShield, title: "Encrypted", command: .encryption)),
            .disclosure(DetailsDisclosureRow(symbol: .checkmarkShield, title: "Encrypted", subtitle: "Earlier messages may be shared", command: .encryption)),
            .staticValue(symbol: .shieldSlash, title: "Not encrypted", value: nil),
            .action(title: "Leave conversation", symbol: nil, isDestructive: true, command: .leave),
            .notificationLevel(title: "Notifications", level: .defaultLevel(.everyMessage), menu: DetailsNotificationMenu(implying: .defaultLevel(.everyMessage))),
        ])
        let view = DetailsCardView(card: card) { _ in }

        view.frame = CGRect(x: 0, y: 0, width: 512, height: view.height(forWidth: 512))
        view.layoutSubtreeIfNeeded()
        view.rowViews.forEach { $0.layoutSubtreeIfNeeded() }
        let rows = view.rowViews

        let sentence = try #require(rows[2].detail)
        #expect(rows.map(\.frame.height) == [81, 78, rows[2].frame.height, 54, 72, 54, 54, 106.5])
        #expect(abs(rows[2].frame.height - (sentence.frame.maxY + 20)) <= 3)
        #expect(rows[0].title.frame.minX == 79)
        #expect(rows[1].title.frame.minX == 19)
        #expect(rows[3].title.frame.minX == 52)
        let link = try #require(rows[0].link)
        #expect(abs(link.frame.maxX - (512 - 21)) < 0.5)
        #expect(abs(link.frame.midY - rows[0].title.frame.midY - 2) <= 1, "Slack's Edit sits 2 pt under a link centred on the label")
        #expect(abs(rows[0].title.frame.midY - (16 + 11)) <= 1)
        let select = try #require(rows[7].select)
        #expect(select.frame == CGRect(x: 21, y: 16 + 22.5 + 16, width: 224, height: 36))
        #expect(select.choice == "All new posts")
        #expect(view.frame.height == 1 + rows.reduce(0) { $0 + $1.frame.height })
        let single = DetailsCardView(card: DetailsCard(rows: [.label(DetailsLabelRow(label: "Name", value: "sglab-launch-1007"))])) { _ in }
        #expect(single.height(forWidth: 512) == 79)
    }

    /// The row widths that fit the read receipts sentence on two lines and on one line.
    private static let checkboxWidths: (wrapped: CGFloat, singleLine: CGFloat) = (360, 720)

    /// The alignment tolerance in points, including glyph side bearings and pixel rounding.
    private static let checkboxTolerance: CGFloat = 1

    /// The box starts at the heading's text edge and centres on the first line even when the sentence wraps.
    @Test(arguments: [false, true]) func detailsCheckboxAlignsWithTheFirstLine(wraps: Bool) throws {
        let width = wraps ? Self.checkboxWidths.wrapped : Self.checkboxWidths.singleLine
        let tolerance = Self.checkboxTolerance
        let row = DetailsRowView(row: .toggle(title: "Send read receipts", isOn: true, toggle: .readReceipts)) { _ in }
        let checkbox = try #require(row.checkbox)
        let sentence = try #require(row.detail)

        row.frame = CGRect(x: 0, y: 0, width: width, height: row.height(forWidth: width))
        row.layoutSubtreeIfNeeded()
        let headingInk = try #require(Self.inkLines(of: row.title).first)
        let boxInk = try #require(Self.inkLines(of: checkbox).first)
        let lines = try Self.inkLines(of: sentence)

        try #require(lines.count == (wraps ? 2 : 1))
        let capHeight = try #require(sentence.font).capHeight
        let firstLineCentre = lines[0].minY + capHeight / 2
        #expect(abs(boxInk.minX - headingInk.minX) <= tolerance)
        #expect(abs(boxInk.midY - firstLineCentre) <= tolerance)
        #expect(lines[0].minX > boxInk.maxX)
        #expect(lines.dropFirst().allSatisfy { abs($0.minX - lines[0].minX) <= tolerance })
    }

    /// Each band of pixels a view draws, as bounds in its flipped parent's coordinates.
    private static func inkLines(of view: NSView) throws -> [CGRect] {
        /// A transparent bitmap at the gallery's fixed scale.
        let bitmap = try ComponentGallery.blankBitmap(size: view.bounds.size)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        /// The drawn pixels, read from the top row down.
        let grid = try PixelGrid(bitmap)
        /// The width and height of one pixel in points.
        let pixel = 1 / CGFloat(ComponentGallery.scale)
        /// The minimum opacity that counts as drawn ink.
        let inkThreshold = 0.5
        /// The merged bounds of successive rows of ink.
        var lines: [CGRect] = []
        for y in 0..<grid.height {
            /// The columns containing ink on this pixel row.
            let columns = (0..<grid.width).filter { grid[x: $0, y: y].alpha > inkThreshold }
            guard let first = columns.first, let last = columns.last else {
                continue
            }
            /// The bounds of this pixel row's ink.
            let band = CGRect(x: CGFloat(first) * pixel, y: CGFloat(y) * pixel, width: CGFloat(last - first + 1) * pixel, height: pixel)
            if let previous = lines.last, previous.maxY == band.minY {
                lines[lines.count - 1] = previous.union(band)
            } else {
                lines.append(band)
            }
        }
        return lines.map { $0.offsetBy(dx: view.frame.minX, dy: view.frame.minY) }
    }

    /// The Members tab is the second tab, after About and before Settings; its count is everyone the member list holds
    /// (asked to join, joined, invited), read through the production feed's rows, its groups in 3.13.5's order (Asked
    /// to Join, Joined, Invited), and while requests wait VoiceOver reads them; a space's sheet has no Members tab.
    @Test func membersTabIsSecondAndCountsEveryone() throws {
        let facts = DetailsMemberFacts(own: DetailsMembersFeedTests.me, canInvite: true, capabilities: try DetailsMembersFeedTests.capabilities(users: [:]))
        let list = DetailsMembersFeedTests.output(
            [try DetailsMembersFeedTests.item("Ava", .join), try DetailsMembersFeedTests.item("Ben", .join), try DetailsMembersFeedTests.item("Ivy", .invite)],
            knocking: [try DetailsMembersFeedTests.item("Kim", .knock)])
        let members = DetailsMembersFeed.rows(of: list, facts: facts)
        let room = DetailsSheetController(
            content: Self.roomContent(members: DetailsMembersTab(count: members.count, requests: members.requests)), settings: nil) { _ in }
        let space = DetailsSheetController(content: Self.roomContent(kind: .space(.roomMonogram(roomID: "!s:example.org", name: "S")), members: nil), settings: nil) { _ in }

        _ = room.view
        _ = space.view
        let tabs = room.header.tabButtons.map(\.tab)
        let membersLabel = room.header.tabButtons.first { $0.tab == .members }?.accessibilityLabel()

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
        let sheet = DetailsSheetController(
            content: Self.roomContent(kind: .group(.roomMonogram(roomID: "!g:example.org", name: "Trail Planning"))), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: 900)

        window.layoutIfNeeded()
        sheet.view.layoutSubtreeIfNeeded()
        let pills = sheet.header.subviews.compactMap { $0 as? DetailsPillButton }.filter { !$0.isHidden }

        #expect(pills.map(\.symbol) == [.star, .bell])
        #expect(pills.allSatisfy { $0.frame.minY == 59.5 && $0.frame.height == 28 })
        #expect(pills.first?.frame.width == 40)
        #expect(!pills.contains { $0.symbol == .phone })
    }

    /// In a short window the identity sits beside the portrait, keeping the actions visible.
    @Test func aShortProfileKeepsItsActionsInSight() throws {
        let bitmap = try #require(FabricComponents.Bitmap.transparent(pixelsWide: 8, pixelsHigh: 8))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
        graphics.setFillColor(CGColor(srgbRed: 0, green: 0.4, blue: 0.4, alpha: 1))
        graphics.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        graphics.flush()
        let photo = try #require(bitmap.cgImage)
        let content = ProfileContent(
            photo: .photo(photo), name: "River Lamp",
            userID: "@river:example.org", isVerified: false, presence: .online, status: nil, localTime: nil,
            buttons: [.message, .call(.menu(.enabled)), .overflow], cards: [])
        let short = ProfilePanelController(content: content) { _ in }
        let tall = ProfilePanelController(content: content) { _ in }

        short.view.frame = CGRect(x: 0, y: 0, width: 400, height: 480)
        short.view.layoutSubtreeIfNeeded()
        short.body.layoutSubtreeIfNeeded()
        tall.view.frame = CGRect(x: 0, y: 0, width: 400, height: 900)
        tall.view.layoutSubtreeIfNeeded()
        tall.body.layoutSubtreeIfNeeded()
        let shortPhoto = short.body.subviews.filter { $0.frame.width == $0.frame.height && $0.frame.width >= 60 }.map(\.frame.width).max()
        let tallPhoto = tall.body.subviews.filter { $0.frame.width == $0.frame.height && $0.frame.width >= 60 }.map(\.frame.width).max()
        let visible = short.scrollView.contentView.documentVisibleRect
        let buttons = short.body.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }

        #expect(shortPhoto == ProfileDocumentMetrics.inlinePortrait)
        #expect(short.body.name.frame.minX > short.body.photo.frame.maxX)
        #expect(short.body.presence.frame.minX > short.body.photo.frame.maxX)
        #expect(tallPhoto == ProfileDocumentMetrics.photoMaximum, "\(String(describing: tallPhoto))")
        #expect(!buttons.isEmpty && buttons.allSatisfy { visible.contains($0.frame) }, "visible \(visible), buttons \(buttons.map(\.frame))")
        let message = try #require(short.body.buttons.first)
        func position(_ height: CGFloat) -> CGFloat {
            short.view.frame.size.height = height
            short.view.layoutSubtreeIfNeeded()
            short.body.layoutSubtreeIfNeeded()
            return message.frame.minY
        }
        let before = position(608)
        let after = position(609)
        #expect(abs(after - before) <= 1)
    }

    @Test func shortProfileScrollControlCannotPressAnActionUnderIt() throws {
        let id = "@marina.print.workshop.technical.coordination:publications.example.org"
        let content = ProfileContent(
            photo: .person(id), name: "Marina Alexandra Hassan and the Design Team", userID: id,
            isVerified: true, presence: .online, status: "Reviewing the revised print and delivery schedule today.",
            localTime: ProfileLocalTime(time: "4:25 PM"), buttons: [.message, .overflow],
            cards: [DetailsCard(rows: [
                .disclosure(DetailsDisclosureRow(title: "Verify", command: .verify)),
                .disclosure(DetailsDisclosureRow(title: "Shared conversations", command: .sharedConversations)),
            ])])
        var commands: [DetailsCommand] = []
        let panel = ProfilePanelController(content: content) { commands.append($0) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 400), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = panel
        let view = panel.view
        window.setContentSize(NSSize(width: 320, height: 400))
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        panel.body.layoutSubtreeIfNeeded()
        let arrow = try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == L10n.profileScrollDown() })
        let point = view.convert(CGPoint(x: arrow.frame.midX, y: arrow.frame.midY), to: nil)
        #expect(!arrow.isHidden && !panel.scrollView.frame.intersects(arrow.frame))
        #expect(view.hitTest(point) === arrow)
        #expect(panel.body.name.frame.maxX <= panel.body.nameMark.frame.minX)
        #expect(panel.body.status.frame.minY > panel.body.photo.frame.maxY)
        #expect(panel.body.userID.isSelectable && panel.body.userID.stringValue == id)
        #expect(panel.body.userID.frame.height > ProfileDocumentMetrics.line)
        let firstSection = try #require(panel.body.cardViews.first)
        #expect(panel.body.userID.frame.maxY < firstSection.frame.minY)
        let cell = try #require(arrow.cell as? NSButtonCell)
        #expect(window.makeFirstResponder(arrow))
        #expect(cell.accessibilityPerformPress())
        #expect(panel.scrollView.documentVisibleRect.minY > 0)
        #expect(arrow.accessibilityLabel() == L10n.profileScrollTop())
        #expect(view.hitTest(point) === arrow && window.firstResponder === arrow)
        let offset = panel.scrollView.documentVisibleRect
        panel.push(DetailsPage(title: "Shared conversations", body: NSView()))
        #expect(window.firstResponder === panel.header.back)
        panel.pop()
        #expect(window.firstResponder === arrow && panel.scrollView.documentVisibleRect == offset)
        #expect(cell.accessibilityPerformPress())
        #expect(panel.scrollView.documentVisibleRect.minY == 0 && commands.isEmpty)
    }

    /// A wide panel keeps the portrait beside the name. A very narrow page stacks them.
    @Test func detailsGeometryMatchesSpec() throws {
        let bitmap = try #require(FabricComponents.Bitmap.transparent(pixelsWide: 8, pixelsHigh: 8))
        let picture = try #require(bitmap.cgImage)
        let content = ProfileContent(
            photo: .photo(picture), name: "Alice Chen",
            userID: "@alice:example.org", isVerified: false, presence: .online, status: "In a meeting", localTime: nil, buttons: [.call(.menu(.enabled)), .overflow], cards: [])
        let wide = ProfilePanelController(content: content) { _ in }
        let narrow = ProfileBodyView(content: content, inset: 20) { _ in }

        wide.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        wide.view.layoutSubtreeIfNeeded()
        wide.body.layoutSubtreeIfNeeded()
        narrow.frame = CGRect(x: 0, y: 0, width: 260, height: 800)
        narrow.layoutSubtreeIfNeeded()
        let photo = wide.body.subviews.first { $0.frame.width == $0.frame.height && $0.frame.width >= 150 }
        let narrowPhoto = narrow.subviews.first { $0.frame.width == $0.frame.height && $0.frame.width >= 150 }

        #expect(wide.scrollView.frame.minY == 49)
        #expect(abs(wide.titleLabel.frame.midY - 24.5) <= 1)
        #expect(photo?.frame.size == CGSize(width: 176, height: 176))
        #expect(photo?.layer?.sublayers?.first?.cornerRadius == 8)
        #expect(photo?.frame.origin == CGPoint(x: 16, y: 16))
        #expect(wide.body.name.frame.minX > wide.body.photo.frame.maxX)
        #expect(wide.body.name.frame.midY < wide.body.photo.frame.maxY)
        #expect(narrowPhoto?.frame.width == 176)
        #expect(narrowPhoto?.layer?.sublayers?.first?.cornerRadius == 8)
    }

    /// The panel and member page use the same clock and align it with the presence text (A6).
    @Test(arguments: [14.0, 20.0], ComponentGalleryAppearance.allCases)
    func profilePresenceAndLocalTimeAlign(inset: Double, appearance: ComponentGalleryAppearance) throws {
        let profile = ProfileBodyView(
            content: ProfileContent(
                photo: .person("@mara:example.org"), name: "Mara", userID: "@mara:example.org",
                isVerified: false, presence: .online, status: nil, localTime: ProfileLocalTime(time: "4:25 PM"), buttons: [], cards: []),
            inset: CGFloat(inset)) { _ in }
        let size = CGSize(width: 370, height: profile.height(forWidth: 370))

        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in profile })
        let clock = profile.clock

        #expect(bitmap.pixelsWide == 740)
        #expect(!profile.presence.isHidden && !profile.localTime.isHidden)
        let expectedX = CGFloat(inset) + 26
        #expect(profile.presence.frame.minX == expectedX)
        #expect(profile.presence.frame.minX == profile.localTime.frame.minX)
        #expect(abs(profile.localTime.frame.midY - profile.presence.frame.midY - 40.4) <= 0.5)
        #expect(clock.frame.size == CGSize(width: 20, height: 20))
        #expect(profile.localTime.font?.pointSize == 15)
    }

    /// The narrow body fits long names, IDs and status text across a presence and time update.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func narrowProfileKeepsItsActionsDuringAnIdentityUpdate(offersMessage: Bool, appearance: ComponentGalleryAppearance) throws {
        let width: CGFloat = 320
        let name = "Marina Alexandra Marina Alexandra Marina Alexandra"
        let user = "@marina.profile.with.a.long.user.id:example.org"
        let status = "Away from this conversation for the morning and back later in the afternoon."
        let content = ProfileContent(
            photo: .person(user), name: name, userID: user, isVerified: false, presence: .online, status: status,
            localTime: ProfileLocalTime(time: "4:25 PM"), buttons: offersMessage ? [.message, .overflow] : [.overflow],
            cards: [DetailsCard(rows: [.disclosure(DetailsDisclosureRow(title: "Shared conversations", command: .sharedConversations))])])
        let profile = ProfileBodyView(content: content, inset: 14) { _ in }
        let size = CGSize(width: width, height: profile.height(forWidth: width))

        let before = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in profile })
        let actions = profile.buttons.map(ObjectIdentifier.init)
        let card = profile.cardViews.first
        let next = content.with(presence: .away, status: status, localTime: ProfileLocalTime(time: "4:26 PM"))
        profile.show(next)
        let after = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in profile })

        #expect(before.pixelsWide == 640 && after.pixelsWide == 640)
        #expect(profile.buttons.count == (offersMessage ? 2 : 1))
        #expect(profile.buttons.map(ObjectIdentifier.init) == actions && profile.cardViews.first === card)
        #expect(profile.name.frame.maxX <= width && profile.userID.frame.maxX <= width)
        #expect(profile.status.frame.height > profile.presence.frame.height)
        #expect(profile.localTime.stringValue.contains("4:26 PM"))
    }

    /// The profile panel's body is as wide as its clip view through every change of the scroll view made without the
    /// panel laying out again, a change of scroller style or a narrower scroll view, so its cards keep equal side insets
    /// and its photo keeps the same leading alignment as the cards.
    @Test func profilePanelBodyFollowsItsClipView() {
        let content = ProfileContent(
            photo: .person("@alice:example.org"), name: "Alice Chen",
            userID: "@alice:example.org", isVerified: false, presence: nil, status: nil, localTime: nil, buttons: [.overflow], cards: [])
        let panel = ProfilePanelController(content: content) { _ in }
        panel.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        panel.view.layoutSubtreeIfNeeded()

        panel.scrollView.scrollerStyle = .legacy
        let legacy = (clip: panel.scrollView.contentView.bounds.width, body: panel.body.frame.width)
        panel.scrollView.setFrameSize(CGSize(width: 320, height: panel.scrollView.frame.height))
        let narrow = (clip: panel.scrollView.contentView.bounds.width, body: panel.body.frame.width)

        #expect(legacy.body == legacy.clip)
        #expect(narrow.clip <= 320)
        #expect(narrow.body == narrow.clip)
    }

    /// The profile's call split button acts by segment, as the header's does: the call segment sends Call and the
    /// chevron only opens the call menu; disabled, both segments are; ringing, the call segment reads Join and the
    /// chevron is gone; the single split takes the row up to the square overflow button.
    /// Ready and ringing alike, the call segment draws Slack's outlined headphones, 16 pt wide, as every call surface
    /// does, never SF's phone.
    @Test func profileCallSplitButtonActsBySegment() throws {
        var commands: [DetailsCommand] = []
        var menus = 0
        let content = { (call: CallToolbarItem) in
            ProfileContent(
                photo: .person("@alice:example.org"), name: "Alice Chen",
                userID: "@alice:example.org", isVerified: false, presence: nil, status: nil, localTime: nil, buttons: [.call(call), .overflow], cards: [])
        }
        let body = ProfileBodyView(content: content(.menu(.enabled)), inset: 20) { commands.append($0) }
        body.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        body.layoutSubtreeIfNeeded()
        let split = try #require(body.callSplit)
        split.onMenu = { _ in menus += 1 }
        let headphones = SlackGlyph.headphones.size(width: DetailsCallSplitButton.glyphWidth)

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

        #expect(afterChevron.commands.isEmpty)
        #expect(afterChevron.menus == 1)
        #expect(afterCall == [.call])
        #expect(width.frame == width.row - 2 * 2 - 8 - 36)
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
    /// The details panes speak Slack's sentence case and Slack's words (`channel-header/039`, `041`, `043`): "All new
    /// posts" for the level that notifies for everything, "Leave conversation" (Slack's "Leave channel"), "Add people",
    /// and every other row, pill, page and choice in sentence case, a name, "ID" or the Settings window's name aside.
    @Test func detailsPanesSpeakSlacksSentenceCase() {
        let words: [String] = [
            L10n.detailsLevelEveryMessage(), L10n.detailsLeave(), L10n.detailsAddPeople(), L10n.detailsSendReadReceipts(),
            L10n.detailsActivity(), L10n.detailsActivitySameAsSettings(), L10n.detailsActivitySetHere(), L10n.detailsBrowseConversations(), L10n.detailsInvitePeople(), L10n.detailsLeaveSpace(),
            L10n.detailsSharedConversations(), L10n.detailsThisConversation(), L10n.detailsLevelMentions(), L10n.detailsHideAlerts(),
            L10n.detailsGroupAskedToJoin(), L10n.detailsCopyLink(), L10n.detailsCopyUserID(),
            FormsCopy.allowGuests, FormsCopy.joinRuleLabel(.invite, space: nil), FormsCopy.joinRuleLabel(.knock, space: nil),
            FormsCopy.turnOnEncryption, SettingsWords.history(.invited),
        ]

        let titleCased = words.filter { text in
            text.split(separator: " ").dropFirst().contains { word in
                guard let first = word.first, first.isUppercase else {
                    return false
                }
                return !["ID", "(All", "Settings"].contains(String(word))
            }
        }

        #expect(titleCased.isEmpty, "\(titleCased)")
        #expect(L10n.detailsLevelEveryMessage() == "All new posts")
        #expect(L10n.detailsLeave() == "Leave conversation")
        #expect(L10n.detailsAddPeople() == "Add people")
        #expect(FormsCopy.joinRuleLabel(.invite, space: nil) == "Only invited people")
    }
    /// The Local Time line says how far the person's zone is from the Mac's (3.13.13): ", 9 hours ahead", ", 3 hours
    /// behind", one hour in the singular, a half hour as a fraction, nothing when the zones agree; VoiceOver reads "Local
    /// time, 4:12 PM, 9 hours ahead"; the profile draws the line and that reading.
    @Test func localTimeLineSaysHowFarAheadOrBehind() {
        let english = Locale(identifier: "en_US")
        let lines: [(Int, String)] = [
            (540, "4:12 PM local time, 9 hours ahead"), (-180, "4:12 PM local time, 3 hours behind"), (60, "4:12 PM local time, 1 hour ahead"),
            (330, "4:12 PM local time, 5.5 hours ahead"), (0, "4:12 PM local time"),
        ]
        let content = ProfileContent(
            photo: .person("@alice:example.org"), name: "Alice Chen", userID: "@alice:example.org", isVerified: false,
            presence: nil, status: nil, localTime: ProfileLocalTime(time: "4:12 PM", minutesAhead: 540), buttons: [], cards: [])

        let shown = lines.map { Self.plain(ProfileLocalTime(time: "4:12 PM", minutesAhead: $0.0).line(locale: english)) }
        let spoken = Self.plain(ProfileLocalTime(time: "4:12 PM", minutesAhead: 540).spoken(locale: english))
        let body = ProfileBodyView(content: content, inset: 14) { _ in }

        #expect(shown == lines.map(\.1))
        #expect(spoken == "Local time, 4:12 PM, 9 hours ahead")
        #expect(Self.plain(body.localTime.stringValue).hasPrefix("4:12 PM local time, 9"))
        #expect(Self.plain(body.localTime.accessibilityLabel() ?? "").hasPrefix("Local time, 4:12 PM, 9"))
    }

    /// `text` without the isolation marks the strings put round their arguments.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2068}", with: "").replacingOccurrences(of: "\u{2069}", with: "")
    }
}
