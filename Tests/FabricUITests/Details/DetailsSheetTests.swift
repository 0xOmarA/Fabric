import AppKit
import FabricComponents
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

    /// Shared conversation placeholders and resolved names take one compact slot and only real targets can open.
    @Test(arguments: [DetailsConversationRow.Style.pending, .shared, .unavailable], ComponentGalleryAppearance.allCases)
    func sharedConversationRowsKeepTheCompactPitch(style: DetailsConversationRow.Style, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let room = try RoomId("!room:fabric.test")
        let title = style == .pending ? "" : style == .shared ? "Design Review" : L10n.detailsSharedRoomUnavailable()
        let row = DetailsRowView(row: .conversation(.init(
            name: title, avatar: .roomMonogram(roomID: room.rawValue, name: title), command: .openConversation(room), style: style))) { _ in }
        let size = CGSize(width: 300, height: row.height(forWidth: 300))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let skeleton = row.subviews.compactMap { $0 as? SkeletonView }.first
        let picture = row.subviews.compactMap { $0 as? AvatarView }.first

        // Assert
        #expect(bitmap.pixelsHigh == 56)
        #expect((skeleton != nil) == (style == .pending))
        #expect((picture?.frame.size == CGSize(width: 20, height: 20)) == (style == .shared))
        #expect((row.rowCommand == .openConversation(room)) == (style == .shared))
        #expect(row.title.isHidden == (style == .pending))
        #expect(!row.title.stringValue.contains(room.rawValue))
    }

    /// The header's notifications pill opens its levels as the sheet's menu card, as every menu of the window opens, also
    /// from VoiceOver's press: the AppKit pop-up it used showed nothing in a window that is not the active app's
    /// (2026-11-27).
    @Test func theNotificationsPillOpensItsLevelsAsACard() throws {
        // Arrange
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: 900)
        window.layoutIfNeeded()

        // Act
        let pressed = sheet.header.notifications.accessibilityPerformPress()
        let card = MenuCard.showing(in: window)
        let shown = card?.isShown
        card?.close(.cancelled)
        window.close()

        // Assert
        #expect(pressed)
        #expect(shown == true, "no menu card in the sheet after the press")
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

    /// The sheet follows its window: shrunk from 760 to 480 pt the window gets the 400 pt sheet, whose list scrolls
    /// inside it, instead of keeping 640 pt and hanging 200 pt below the window; grown back, the 640 pt sheet returns
    /// (C-393).
    @Test func theSheetFollowsItsWindowsHeight() {
        // Arrange
        let parent = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        parent.isReleasedWhenClosed = false
        let sheet = DetailsSheetController(content: Self.roomContent(), settings: nil) { _ in }
        let window = sheet.makeWindow(windowHeight: parent.frame.height)
        sheet.follow(parent: parent)
        let opened = window.contentView?.frame.height

        // Act
        parent.setFrame(CGRect(x: 0, y: 0, width: 760, height: 480), display: false)
        let shrunk = window.contentView?.frame.height
        parent.setFrame(CGRect(x: 0, y: 0, width: 760, height: 900), display: false)
        let grown = window.contentView?.frame.height
        parent.close()

        // Assert
        #expect(opened == 640)
        #expect(shrunk == 400, "\(String(describing: shrunk))")
        #expect(grown == 640, "\(String(describing: grown))")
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
    /// starts 20 pt in (after the avatar 80 pt in and after an action's glyph 53 pt in) and
    /// the link ends 20 pt from the trailing edge, centred on the label's line.
    @Test func detailsCardRowFormsFollowTheGeometry() throws {
        // Arrange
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
        let select = try #require(rows[7].select)
        #expect(select.frame == CGRect(x: 20, y: 16 + 22 + 16, width: 224, height: 36))
        #expect(select.choice == "All new posts")
        #expect(view.frame.height == 1 + rows.reduce(0) { $0 + $1.frame.height })
        let single = DetailsCardView(card: DetailsCard(rows: [.label(DetailsLabelRow(label: "Name", value: "sglab-launch-1007"))])) { _ in }
        #expect(single.height(forWidth: 512) == 78)
    }

    /// The row widths that fit the read receipts sentence on two lines and on one line.
    private static let checkboxWidths: (wrapped: CGFloat, singleLine: CGFloat) = (360, 720)

    /// The alignment tolerance in points, including glyph side bearings and pixel rounding.
    private static let checkboxTolerance: CGFloat = 1

    /// The box starts at the heading's text edge and centres on the first line even when the sentence wraps.
    @Test(arguments: [false, true]) func detailsCheckboxAlignsWithTheFirstLine(wraps: Bool) throws {
        // Arrange
        let width = wraps ? Self.checkboxWidths.wrapped : Self.checkboxWidths.singleLine
        let tolerance = Self.checkboxTolerance
        let row = DetailsRowView(row: .toggle(title: "Send read receipts", isOn: true, toggle: .readReceipts)) { _ in }
        let checkbox = try #require(row.checkbox)
        let sentence = try #require(row.detail)

        // Act
        row.frame = CGRect(x: 0, y: 0, width: width, height: row.height(forWidth: width))
        row.layoutSubtreeIfNeeded()
        let headingInk = try #require(Self.inkLines(of: row.title).first)
        let boxInk = try #require(Self.inkLines(of: checkbox).first)
        let lines = try Self.inkLines(of: sentence)

        // Assert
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
        let bitmap = try GalleryRenderer.blankBitmap(size: view.bounds.size)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        /// The drawn pixels, read from the top row down.
        let grid = try PixelGrid(bitmap)
        /// The width and height of one pixel in points.
        let pixel = 1 / CGFloat(GalleryRenderer.scale)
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

    /// In a short window (760 × 480: the profile shows about 400 pt of its body) the portrait is at most 120 pt, so the
    /// name, presence and the action buttons show without scrolling (A137: the 240 pt portrait pushed every action below
    /// the fold); a tall profile keeps the 240 pt portrait.
    @Test func aShortProfileKeepsItsActionsInSight() throws {
        // Arrange
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 8, pixelsHigh: 8))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
        graphics.setFillColor(CGColor(srgbRed: 0, green: 0.4, blue: 0.4, alpha: 1))
        graphics.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        graphics.flush()
        let photo = try #require(bitmap.cgImage)
        let content = ProfileContent(
            context: .person("River Lamp"), photo: .photo(photo), name: "River Lamp",
            userID: "@river:example.org", isVerified: false, presence: .online, status: nil, localTime: nil,
            buttons: [.message, .call(.menu(.enabled)), .overflow], cards: [])
        let short = ProfilePanelController(content: content) { _ in }
        let tall = ProfilePanelController(content: content) { _ in }

        // Act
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

        // Assert
        #expect(shortPhoto == ProfileDocumentMetrics.shortPanePortrait, "\(String(describing: shortPhoto))")
        #expect(tallPhoto == PersonPictureTokens.profileMaximum, "\(String(describing: tallPhoto))")
        #expect(!buttons.isEmpty && buttons.allSatisfy { visible.contains($0.frame) }, "visible \(visible), buttons \(buttons.map(\.frame))")
    }

    /// With context the profile uses a 78 pt header; the photo fits up to 240 pt and shares the body inset with the name.
    @Test func detailsGeometryMatchesSpec() throws {
        // Arrange
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 8, pixelsHigh: 8))
        let picture = try #require(bitmap.cgImage)
        let content = ProfileContent(
            context: .person("Alice Chen"), photo: .photo(picture), name: "Alice Chen",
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
        #expect(wide.scrollView.frame.minY == 78)
        #expect(wide.header.conversationLink.isHidden)
        #expect(wide.header.contextRule.frame.height == 1)
        #expect(abs(wide.titleLabel.frame.midY - 22) <= 1)
        #expect(photo?.frame.size == CGSize(width: 240, height: 240))
        #expect(photo?.layer?.sublayers?.first?.cornerRadius == 12)
        #expect(photo?.frame.origin == CGPoint(x: 20, y: 16))
        #expect(abs(wide.body.name.frame.minY - (16 + 240 + 16)) < 0.5)
        #expect(wide.body.name.frame.minX == 20)
        #expect(narrowPhoto?.frame.width == 220)
        #expect(narrowPhoto?.layer?.sublayers?.first?.cornerRadius == 12)
    }

    /// The panel and member page use the same clock and align it with the presence text (A6).
    @Test(arguments: [14.0, 20.0], ComponentGalleryAppearance.allCases)
    func profilePresenceAndLocalTimeAlign(inset: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let profile = ProfileBodyView(
            content: ProfileContent(
                context: nil, photo: .person("@mara:example.org"), name: "Mara", userID: "@mara:example.org",
                isVerified: false, presence: .online, status: nil, localTime: ProfileLocalTime(time: "4:25 PM"), buttons: [], cards: []),
            inset: CGFloat(inset)) { _ in }
        let size = CGSize(width: 370, height: profile.height(forWidth: 370))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in profile })
        let clock = profile.clock

        // Assert
        #expect(bitmap.pixelsWide == 740)
        #expect(!profile.presence.isHidden && !profile.localTime.isHidden)
        let expectedX = CGFloat(inset) + 20
        #expect(profile.presence.frame.minX == expectedX)
        #expect(profile.presence.frame.minX == profile.localTime.frame.minX)
        #expect(abs(profile.localTime.frame.midY - profile.presence.frame.midY - 26) <= 0.5)
        #expect(clock.frame.size == CGSize(width: 12, height: 12))
        #expect(profile.localTime.font?.pointSize == 13)
    }

    /// The narrow body fits long names, IDs and status text across a presence and time update.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func narrowProfileKeepsItsActionsDuringAnIdentityUpdate(offersMessage: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 320
        let name = "Marina Alexandra Marina Alexandra Marina Alexandra"
        let user = "@marina.profile.with.a.long.user.id:example.org"
        let status = "Away from this conversation for the morning and back later in the afternoon."
        let content = ProfileContent(
            context: nil, photo: .person(user), name: name, userID: user, isVerified: false, presence: .online, status: status,
            localTime: ProfileLocalTime(time: "4:25 PM"), buttons: offersMessage ? [.message, .overflow] : [.overflow],
            cards: [DetailsCard(rows: [.disclosure(DetailsDisclosureRow(title: "Shared conversations", command: .sharedConversations))])])
        let profile = ProfileBodyView(content: content, inset: 14) { _ in }
        let size = CGSize(width: width, height: profile.height(forWidth: width))

        // Act
        let before = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in profile })
        let actions = profile.buttons.map(ObjectIdentifier.init)
        let card = profile.cardViews.first
        let next = content.with(presence: .away, status: status, localTime: ProfileLocalTime(time: "4:26 PM"))
        profile.show(next)
        let after = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in profile })

        // Assert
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
        // Arrange
        let content = ProfileContent(
            context: .person("Alice Chen"), photo: .person("@alice:example.org"), name: "Alice Chen",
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
    /// chevron is gone; the split takes half the buttons row as Slack's profile buttons do, the square overflow after it.
    /// Ready and ringing alike, the call segment draws Slack's outlined headphones, 16 pt wide, as every call surface
    /// does, never SF's phone.
    @Test func profileCallSplitButtonActsBySegment() throws {
        // Arrange
        var commands: [DetailsCommand] = []
        var menus = 0
        let content = { (call: CallToolbarItem) in
            ProfileContent(
                context: .person("Alice Chen"), photo: .person("@alice:example.org"), name: "Alice Chen",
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
        #expect(width.frame == ((width.row - DetailsMetrics.overflowSide - 2 * DetailsMetrics.pillGap) / 2).rounded(.down))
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
    /// The profile's buttons are Slack's profile pane buttons (`people/027`, the gallery's profile): 30 pt tall with an
    /// 8 pt radius and their words in 15 pt Bold, side by side, each half the row less the square 30 pt overflow (the
    /// panel's Call split button and the person page's Message alike), never stretched across the pane.
    @Test func profileButtonsAreSlacksSize() throws {
        // Arrange
        let make = { (buttons: [ProfileButton]) in
            ProfileContent(
                context: .person("Alice Chen"), photo: .person("@alice:example.org"), name: "Alice Chen",
                userID: "@alice:example.org", isVerified: false, presence: nil, status: nil, localTime: nil, buttons: buttons, cards: [])
        }
        let panel = ProfileBodyView(content: make([.call(.menu(.enabled)), .overflow]), inset: 14) { _ in }
        let page = ProfileBodyView(content: make([.message, .overflow]), inset: 28) { _ in }
        panel.frame = CGRect(x: 0, y: 0, width: 432, height: 800)
        page.frame = CGRect(x: 0, y: 0, width: 580, height: 800)

        // Act
        panel.layoutSubtreeIfNeeded()
        page.layoutSubtreeIfNeeded()
        let split = try #require(panel.callSplit)
        let message = try #require(page.buttons.first)
        let overflow = try #require(page.buttons.last)

        // Assert
        let panelRow = 432 - 2 * 14.0
        let pageRow = 580 - 2 * 28.0
        #expect(abs(split.frame.width - ((panelRow - 30 - 16) / 2).rounded(.down)) < 0.5, "\(split.frame)")
        #expect(split.frame.width < panelRow * 0.5, "\(split.frame)")
        #expect(abs(message.frame.width - ((pageRow - 30 - 16) / 2).rounded(.down)) < 0.5, "\(message.frame)")
        #expect(split.frame.height == 30 && message.frame.height == 30 && overflow.frame.size == CGSize(width: 30, height: 30))
        #expect(split.layer?.cornerRadius == 8 && message.layer?.cornerRadius == 8 && overflow.layer?.cornerRadius == 8)
        #expect(message.words.font?.pointSize == 15 && split.call.words.font?.pointSize == 15)
        #expect(overflow.frame.minX - message.frame.maxX == 8)
    }
    /// The details panes speak Slack's sentence case and Slack's words (`channel-header/039`, `041`, `043`): "All new
    /// posts" for the level that notifies for everything, "Leave conversation" (Slack's "Leave channel"), "Add people",
    /// and every other row, pill, page and choice in sentence case, a name, "ID" or the Settings window's name aside.
    @Test func detailsPanesSpeakSlacksSentenceCase() {
        // Arrange
        let words: [String] = [
            L10n.detailsLevelEveryMessage(), L10n.detailsLeave(), L10n.detailsAddPeople(), L10n.detailsSendReadReceipts(),
            L10n.detailsActivity(), L10n.detailsActivitySameAsSettings(), L10n.detailsActivitySetHere(), L10n.detailsBrowseConversations(), L10n.detailsInvitePeople(), L10n.detailsLeaveSpace(),
            L10n.detailsSharedConversations(), L10n.detailsThisConversation(), L10n.detailsLevelMentions(), L10n.detailsHideAlerts(),
            L10n.detailsGroupAskedToJoin(), L10n.detailsCopyLink(), L10n.detailsCopyUserID(),
            FormsCopy.allowGuests, FormsCopy.joinRuleLabel(.invite, space: nil), FormsCopy.joinRuleLabel(.knock, space: nil),
            FormsCopy.turnOnEncryption, SettingsWords.history(.invited),
        ]

        // Act
        let titleCased = words.filter { text in
            text.split(separator: " ").dropFirst().contains { word in
                guard let first = word.first, first.isUppercase else {
                    return false
                }
                return !["ID", "(All", "Settings"].contains(String(word))
            }
        }

        // Assert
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
        // Arrange
        let english = Locale(identifier: "en_US")
        let lines: [(Int, String)] = [
            (540, "4:12 PM local time, 9 hours ahead"), (-180, "4:12 PM local time, 3 hours behind"), (60, "4:12 PM local time, 1 hour ahead"),
            (330, "4:12 PM local time, 5.5 hours ahead"), (0, "4:12 PM local time"),
        ]
        let content = ProfileContent(
            context: nil, photo: .person("@alice:example.org"), name: "Alice Chen", userID: "@alice:example.org", isVerified: false,
            presence: nil, status: nil, localTime: ProfileLocalTime(time: "4:12 PM", minutesAhead: 540), buttons: [], cards: [])

        // Act
        let shown = lines.map { Self.plain(ProfileLocalTime(time: "4:12 PM", minutesAhead: $0.0).line(locale: english)) }
        let spoken = Self.plain(ProfileLocalTime(time: "4:12 PM", minutesAhead: 540).spoken(locale: english))
        let body = ProfileBodyView(content: content, inset: 14) { _ in }

        // Assert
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



