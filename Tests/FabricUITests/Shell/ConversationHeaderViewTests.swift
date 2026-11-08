import AppKit
import FabricUI
import Testing

/// The conversation header's view (DESIGN.md C35, 3.7): its glass is exactly its capsules in one container, every
/// capsule lands on whole points, the tabs go back to Messages for another conversation, the call split button follows
/// its state, and a preview shows its name as plain text.
@MainActor
struct ConversationHeaderViewTests {
    /// A room's header content with a facepile of `count` members, for the conversation `id`.
    static func room(_ id: String, count: Int = 12, tabs: HeaderTabs = .all, call: CallToolbarItem = .hidden) -> ConversationHeaderContent {
        ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .off, notEncrypted: true, topic: "Weekly critique of the shell",
            members: HeaderMembers(
                faces: ["@ava:example.org", "@ben:example.org", "@maya:example.org"].map { .defaultAvatar(userID: $0) }, count: count),
            alerts: .alerting, tabs: tabs, conversation: id, details: tabs == .all ? .offered : .none, find: tabs == .all, call: call)
    }

    /// A header 1,000 pt wide showing `content`, laid out.
    static func header(showing content: ConversationHeaderContent) -> ConversationHeaderView {
        let header = ConversationHeaderView()
        header.frame = CGRect(x: 0, y: 0, width: 1_000, height: 78)
        header.show(content)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// Every glass view in `view`'s tree.
    static func glass(in view: NSView) -> [NSGlassEffectView] {
        view.subviews.flatMap { sub in (sub as? NSGlassEffectView).map { [$0] + glass(in: $0) } ?? glass(in: sub) }
    }

    /// The header's glass is its capsules and nothing else, each its own shape, all inside the one container with spacing
    /// 0 (3.7.2): a room shows the facepile and the actions, a one-to-one conversation offering a call the call split
    /// button and the actions; the title, badge, topic and tabs are never glass.
    @Test func headerGlassIsOnlyTheCapsules() throws {
        // Arrange
        let room = Self.header(showing: Self.room("!room"))
        let person = Self.header(
            showing: ConversationHeaderContent(
                name: "Ava Chen", kind: .person(.defaultAvatar(userID: "@ava:example.org")), star: .off, notEncrypted: false,
                topic: nil, members: nil, alerts: .alerting, tabs: .all, conversation: "!dm", call: .menu(.enabled), callPeer: "Ava Chen"))

        // Act
        let roomGlass = Self.glass(in: room).filter { !$0.isHidden }
        let personGlass = Self.glass(in: person).filter { !$0.isHidden }
        let containers = room.subviews.compactMap { $0 as? NSGlassEffectContainerView }
        let container = try #require(containers.first)

        // Assert
        #expect(roomGlass.map(ObjectIdentifier.init) == [room.facepileCapsule, room.actionsCapsule].map(ObjectIdentifier.init))
        #expect(personGlass.map(ObjectIdentifier.init) == [person.callCapsule, person.actionsCapsule].map(ObjectIdentifier.init))
        #expect(room.glassShapes.count == 2)
        #expect(containers.count == 1)
        #expect(containers.first?.spacing == 0)
        #expect(roomGlass.allSatisfy { $0.isDescendant(of: container) })
    }

    /// Each capsule is a whole number of points wide at whole points in the header, so the glass and its text land on
    /// pixels and a snapshot at the backing scale keeps the facepile's avatars and count (a 68.5 pt capsule did not).
    @Test func capsulesSitOnWholePoints() {
        // Arrange
        let counts = [2, 7, 12, 128, 1_204]

        // Act
        let frames = counts.flatMap { count in
            let header = Self.header(showing: Self.room("!room\(count)", count: count))
            return header.glassShapes.map { $0.convert($0.bounds, to: header) }
        }

        // Assert
        #expect(frames.count == counts.count * 2)
        for frame in frames {
            #expect(frame.minX == frame.minX.rounded() && frame.width == frame.width.rounded() && frame.minY == frame.minY.rounded(), "\(frame)")
        }
    }

    /// Choosing Threads keeps Threads selected while the same conversation is shown again, and another conversation
    /// shows its Messages tab; a header offering only Messages (an invite) selects Messages, with the underline under it.
    @Test func headerTabsGoBackToMessagesForAnotherConversation() throws {
        // Arrange
        let header = Self.header(showing: Self.room("!first"))
        header.select(.threads)

        // Act
        header.show(Self.room("!first", count: 13))
        let sameConversation = header.selectedTab
        header.select(.files)
        header.show(Self.room("!second"))
        let otherConversation = header.selectedTab
        header.select(.pins)
        header.show(Self.room("!invite", tabs: .messagesOnly))
        header.layoutSubtreeIfNeeded()
        let invite = header.selectedTab
        let messages = try #require(header.tabs.first)

        // Assert
        #expect(sameConversation == .threads)
        #expect(otherConversation == .messages)
        #expect(invite == .messages)
        #expect(header.underline.isHidden == false)
        #expect(header.underline.frame.minX == messages.frame.minX)
        #expect(header.tabs.dropFirst().allSatisfy { $0.isHidden })
    }

    /// The call split button shows only with a call to offer: ready with the phone segment and the chevron, Join with a
    /// single segment, and nothing where no call can be placed; its segment calls the window's call action.
    @Test func callSplitButtonFollowsItsState() {
        // Arrange
        let ready = Self.header(showing: Self.room("!a", call: .menu(.enabled)))
        let join = Self.header(showing: Self.room("!b", call: .join(JoinItem(purpose: .answer, enablement: .enabled))))
        let none = Self.header(showing: Self.room("!c"))
        var pressed = 0
        ready.onCall = { pressed += 1 }

        // Act
        ready.callButton.performClick(nil)

        // Assert
        #expect(ready.callCapsule.isHidden == false)
        #expect(ready.callChevron.isHidden == false)
        #expect(ready.callButton.image?.accessibilityDescription?.isEmpty == false)
        #expect(ready.callCapsule.frame.width == 52)
        #expect(join.callChevron.isHidden)
        #expect(join.callButton.title == "Join")
        #expect(none.callCapsule.isHidden)
        #expect(pressed == 1)
    }

    /// While the conversation's call is under way the call button is Slack's green huddle button (`huddles/038`): a
    /// 68 x 32 pt `callActive` rounded rectangle of radius 8 on the capsules' centre line, Slack's headphones in its
    /// 42 pt main segment whatever the call's media, a hairline at 42 pt, then the chevron; Join is the green headphones
    /// and the word with no chevron; the ready button keeps its 28 pt glass capsule with no fill.
    @Test func inCallButtonIsSlacksGreenButtonWithTheCallsGlyph() {
        // Arrange
        let video = Self.header(showing: Self.room("!v", call: .join(JoinItem(purpose: .showCall, enablement: .enabled, video: true))))
        let voice = Self.header(showing: Self.room("!p", call: .join(JoinItem(purpose: .showCall, enablement: .enabled, video: false))))
        let join = Self.header(showing: Self.room("!j", call: .join(JoinItem(purpose: .answer, enablement: .enabled))))
        let ready = Self.header(showing: Self.room("!r", call: .menu(.enabled)))
        let headphones = FabricSymbol.image(SymbolUse(.headphones, ConversationHeaderView.inCallGlyph))?.accessibilityDescription

        // Act
        let glyphs = [video, voice, join].map { $0.callButton.image?.accessibilityDescription }
        let fill = video.callFill.layer?.backgroundColor.map { FabricColor.components(of: NSColor(cgColor: $0) ?? .clear, in: .light) }
        let segments = (main: video.callButton.frame, divider: video.callDivider.frame, chevron: video.callChevron.frame)
        let centres = [video.callCapsule.frame.midY, ready.callCapsule.frame.midY, video.actionsCapsule.frame.midY]

        // Assert
        #expect(glyphs.allSatisfy { $0 == headphones && $0 != nil })
        #expect(!video.callFill.isHidden && [FabricColor.resolved(.callActive, in: .light), FabricColor.resolved(.callActive, in: .dark)].contains(fill))
        #expect(video.callButton.contentTintColor == FabricColor.color(.onPrimary))
        #expect(video.callCapsule.frame.size == CGSize(width: 68, height: 32) && video.callCapsule.cornerRadius == 8)
        #expect(video.callFill.frame == CGRect(x: 0, y: 0, width: 68, height: 32) && video.callFill.layer?.cornerRadius == 8)
        #expect(segments.main == CGRect(x: 0, y: 0, width: 42, height: 32))
        #expect(!video.callDivider.isHidden && segments.divider.minX == 42 && segments.divider.width == 1)
        #expect(!video.callChevron.isHidden && video.callChevron.isEnabled && segments.chevron.minX == 43 && segments.chevron.maxX == 68)
        #expect(centres[0] == centres[1] && centres[0] == centres[2])
        #expect(join.callChevron.isHidden && join.callDivider.isHidden && join.callCapsule.frame.height == 32 && join.callButton.title == "Join")
        #expect(ready.callFill.isHidden && ready.callDivider.isHidden && ready.callCapsule.frame.size == CGSize(width: 52, height: 28))
    }

    /// A joined conversation's kind, name and chevron are one button that opens the details, and its facepile opens the
    /// members; a preview's title is plain text with no chevron and no Find.
    @Test func titleAndFacepileOpenTheirSurfaces() {
        // Arrange
        let joined = Self.header(showing: Self.room("!joined"))
        let preview = Self.header(showing: Self.room("!preview", tabs: .messagesOnly))
        var details = 0
        var members = 0
        joined.onDetails = { details += 1 }
        joined.onMembers = { members += 1 }

        // Act
        joined.titleButton.performClick(nil)
        joined.facepileButton.performClick(nil)

        // Assert
        #expect(details == 1)
        #expect(members == 1)
        #expect(joined.titleButton.isHidden == false)
        #expect(preview.titleButton.isHidden)
        #expect(preview.find.isHidden)
        #expect(joined.find.isHidden == false)
        #expect(joined.star.action == FabricMenuAction.togglePin.selector)
        #expect(joined.find.action == FabricMenuAction.findInConversation.selector)
    }

    /// The "Not encrypted" badge is decided before the name takes its room: where keeping it would leave the name less
    /// than 120 pt though the name fits whole without it (a narrow header: the thread card open, a result beside the
    /// search results), the badge is left out and the name keeps its whole width, never truncated for a badge that is
    /// then hidden; where both fit, both show. The narrow header is the wide one less what the wide one leaves between
    /// the badge's leading edge and the capsules' 12 pt margin, plus 10 pt: room for the whole name, too little for the
    /// badge.
    @Test func badgeGivesWayToTheWholeName() throws {
        // Arrange
        let content = ConversationHeaderContent(
            name: "glass-experiments", kind: .publicRoom, star: .off, notEncrypted: true, topic: nil,
            members: HeaderMembers(faces: [.defaultAvatar(userID: "@ava:example.org")], count: 12), alerts: .alerting, tabs: .all,
            conversation: "!glass", details: .offered, find: true, call: .hidden)
        let wide = Self.header(showing: content)
        let wideBadge = try #require(wide.notEncryptedBadgeFrame)
        let capsulesLeading = try #require(wide.glassShapes.map { $0.convert($0.bounds, to: wide).minX }.min())
        let spare = capsulesLeading - 12 - (wideBadge.minX - FabricMetric[.headerBadgeGap])
        let narrowWidth = (1_000 - spare + 10).rounded(.up)

        // Act
        let narrow = ConversationHeaderView()
        narrow.frame = CGRect(x: 0, y: 0, width: narrowWidth, height: 78)
        narrow.show(content)
        narrow.layoutSubtreeIfNeeded()

        // Assert
        #expect(wide.nameFrame.frame.width.rounded(.up) >= wide.nameFrame.whole)
        #expect(wideBadge.minX > wide.nameFrame.frame.maxX)
        #expect(narrow.notEncryptedBadgeFrame == nil)
        #expect(narrow.nameFrame.frame.width.rounded(.up) >= narrow.nameFrame.whole, "the name is truncated at \(narrowWidth) pt")
    }
}

/// The rail's places (DESIGN.md 3.3.4): every tile 36 pt and centred on x 36, the account tile at y 50, the tabs on a 60
/// pt pitch from y 102, the hairline at y 282, + 108 pt and the own avatar 60 pt above the window's bottom, read in
/// window coordinates (the rail starts at the band's foot, y 40).
@MainActor
struct RailGeometryTests {
    /// The rail of a window `height` tall, laid out.
    static func rail(windowHeight height: CGFloat) -> RailView {
        let rail = RailView()
        rail.frame = CGRect(x: 0, y: 0, width: 72, height: height - 40)
        rail.hasSpaces = true
        rail.layoutSubtreeIfNeeded()
        return rail
    }

    /// At 1440 x 900 and 760 x 480 every tile is where 3.3.4 puts it.
    @Test func railGeometryMatchesSpec() {
        for height in [CGFloat(900), 480] {
            // Arrange
            let rail = Self.rail(windowHeight: height)

            // Act
            let window = { (frame: CGRect) in frame.offsetBy(dx: 0, dy: 40) }
            let tabs = rail.tabTiles.map { window($0.frame) }

            // Assert
            #expect(window(rail.accountTile.frame) == CGRect(x: 18, y: 50, width: 36, height: 36))
            #expect(tabs == [102, 162, 222].map { CGRect(x: 18, y: $0, width: 36, height: 36) })
            #expect(window(rail.createTile.frame) == CGRect(x: 18, y: height - 108, width: 36, height: 36))
            #expect(window(rail.profileTile.frame) == CGRect(x: 18, y: height - 60, width: 36, height: 36))
            #expect((rail.tabTiles + [rail.accountTile, rail.createTile, rail.profileTile]).allSatisfy { $0.frame.midX == 36 })
        }
    }

    /// A locked account's rail takes no clicks on its tabs or +, and its account tile still opens the account menu.
    @Test func lockedRailKeepsOnlyTheAccountTile() {
        // Arrange
        let rail = Self.rail(windowHeight: 900)
        var menus = 0
        rail.accountMenu = {
            menus += 1
            return nil
        }

        // Act
        rail.isLocked = true
        rail.accountTile.performClick(nil)

        // Assert
        #expect(rail.tabTiles.allSatisfy { !$0.isEnabled })
        #expect(rail.createTile.isEnabled == false)
        #expect(rail.accountTile.isEnabled)
        #expect(menus == 1)
    }
}

/// The list pane clips its content to its corners (2.4), so the selected first row's fill never draws square over the
/// field at the pane's top corners: all four corners while floating, the top leading one alone edge to edge.
@MainActor
struct ListPaneClipTests {
    /// The clip rounds 12 pt corners and masks what it holds, all four floating and the top leading one edge to edge.
    @Test func listPaneClipsItsContentToItsCorners() throws {
        // Arrange
        let options = DisplayOptionsSource.shared
        let state = FieldState(options: options)
        let field = FieldView(state: state, frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let content = NSViewController()
        content.view = NSView()
        let pane = ListPaneController(content: content, state: state, field: field)
        _ = pane.view

        // Act
        let layer = try #require(pane.clip.layer)
        let floating = layer.maskedCorners
        pane.corners = .edgeToEdge
        let edgeToEdge = layer.maskedCorners

        // Assert
        #expect(content.view.isDescendant(of: pane.clip))
        #expect(layer.masksToBounds)
        #expect(layer.cornerRadius == 12)
        #expect(floating == [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner])
        #expect(edgeToEdge == .layerMinXMaxYCorner)
    }
}
