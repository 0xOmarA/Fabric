import AppKit
import FabricUI
import Testing

/// The conversation header's view (DESIGN.md C35, 3.7) as Slack's channel header: its glass is exactly its buttons, the
/// trailing ones in one container, every shape lands on whole points, the tabs go back to Messages for another
/// conversation with Slack's overhanging underline, the call split button follows its state, and a preview shows its
/// name as plain text.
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
        header.frame = CGRect(x: 0, y: 0, width: 1_000, height: ConversationHeaderView.height)
        header.show(content)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// Every glass view in `view`'s tree.
    static func glass(in view: NSView) -> [NSGlassEffectView] {
        view.subviews.flatMap { sub in (sub as? NSGlassEffectView).map { [$0] + glass(in: $0) } ?? glass(in: sub) }
    }

    /// The header's glass is its buttons and nothing else, each its own shape (3.7.2): a room shows the star, the
    /// facepile, the bell and Find, a one-to-one conversation offering a call the call split button, the bell and Find
    /// and no star, as Slack's DM header; the star sits in a container of its own and the trailing ones in one container,
    /// each with spacing 0, and More, the title, the badge and the tabs are never glass.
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
        let starContainer = try #require(containers.first)
        let container = try #require(containers.last)

        // Assert
        #expect(
            roomGlass.map(ObjectIdentifier.init)
                == [room.starCapsule, room.facepileCapsule, room.bellCapsule, room.findCapsule].map(ObjectIdentifier.init))
        #expect(personGlass.map(ObjectIdentifier.init) == [person.callCapsule, person.bellCapsule, person.findCapsule].map(ObjectIdentifier.init))
        #expect(room.glassShapes.count == 4)
        #expect(containers.count == 2)
        #expect(containers.allSatisfy { $0.spacing == 0 })
        #expect(room.starCapsule.isDescendant(of: starContainer))
        #expect(roomGlass.dropFirst().allSatisfy { $0.isDescendant(of: container) })
        #expect(roomGlass.contains { room.more.isDescendant(of: $0) } == false)
    }

    /// A shape the header stops showing leaves the glass container, so the container never draws the previous
    /// conversation's facepile behind a one-to-one conversation's call button; it comes back, in order, with the next
    /// room.
    @Test func hiddenShapesLeaveTheGlassContainer() throws {
        // Arrange
        let header = Self.header(showing: Self.room("!room"))
        let person = ConversationHeaderContent(
            name: "Ava Chen", kind: .person(.defaultAvatar(userID: "@ava:example.org")), star: .off, notEncrypted: false, topic: nil, members: nil,
            alerts: .alerting, tabs: .all, conversation: "!dm", call: .menu(.enabled), callPeer: "Ava Chen")
        let container = try #require(header.subviews.compactMap { $0 as? NSGlassEffectContainerView }.last)

        // Act
        header.show(person)
        header.layoutSubtreeIfNeeded()
        let inPerson = Self.glass(in: container).map(ObjectIdentifier.init)
        header.show(Self.room("!other"))
        header.layoutSubtreeIfNeeded()
        let inRoom = Self.glass(in: container).map(ObjectIdentifier.init)

        // Assert
        #expect(inPerson == [header.callCapsule, header.bellCapsule, header.findCapsule].map(ObjectIdentifier.init))
        #expect(inRoom == [header.facepileCapsule, header.bellCapsule, header.findCapsule].map(ObjectIdentifier.init))
    }

    /// More is Slack's kebab: a plain button whose dots stand one above another (the ink drawn is taller than wide),
    /// centred 25 pt from the trailing edge; a one-to-one conversation shows no star, as Slack's DM header.
    @Test func moreIsAPlainVerticalEllipsis() throws {
        // Arrange
        let header = Self.header(showing: Self.room("!room"))
        let person = Self.header(
            showing: ConversationHeaderContent(
                name: "Ava Chen", kind: .person(.defaultAvatar(userID: "@ava:example.org")), star: .off, notEncrypted: false, topic: nil,
                members: nil, alerts: .alerting, tabs: .all, conversation: "!dm"))
        // Act
        let ink = try Self.inkBounds(of: header.more)

        // Assert
        #expect(ink.height > ink.width * 2, "\(ink)")
        #expect(header.more.isBordered == false)
        #expect(header.bounds.width - header.more.frame.midX == 25)
        #expect(header.starCapsule.isHidden == false)
        #expect(person.starCapsule.isHidden)
    }

    /// The bounds of the pixels `view` draws, in the pixels of its cached display.
    static func inkBounds(of view: NSView) throws -> CGRect {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        var ink = CGRect.null
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return ink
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
        #expect(frames.count == counts.count * 4)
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
        #expect(header.underline.frame.minX == messages.frame.minX - ConversationHeaderView.underlineOverhang)
        #expect(header.underline.frame.maxX == messages.frame.maxX + ConversationHeaderView.underlineOverhang)
        #expect(header.tabs.dropFirst().allSatisfy { $0.isHidden })
    }

    /// The call split button shows only with a call to offer: ready with Slack's headphones segment, a divider and the
    /// chevron (58 pt, as Slack's huddle button), Join with a single segment, and nothing where no call can be placed;
    /// its segment calls the window's call action.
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
        #expect(ready.callCapsule.frame.width == 58)
        #expect(join.callChevron.isHidden)
        #expect(join.callButton.title == "Join")
        #expect(none.callCapsule.isHidden)
        #expect(pressed == 1)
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
}

/// The header's ink as Slack's (channel-header/009 and /011 at 2x), read from the header drawn offscreen on a white
/// card: the padlock, the tabs' spacing and the buttons' grey.
@MainActor
struct HeaderInkTests {
    /// The columns, in points, where `grid` has ink (a pixel at least half covered: darker than 0.6 in green) between
    /// rows `rows` (points),
    /// as runs of columns no more than `gap` points apart.
    static func inkRuns(_ grid: PixelGrid, rows: ClosedRange<CGFloat>, from start: CGFloat, to end: CGFloat, gap: CGFloat) -> [ClosedRange<CGFloat>] {
        var runs: [ClosedRange<CGFloat>] = []
        let rowPixels = Int(rows.lowerBound * 2)...Int(rows.upperBound * 2)
        for column in Int(start * 2)..<Int(end * 2) where rowPixels.contains(where: { grid[x: column, y: $0].green < 0.6 }) {
            let x = CGFloat(column) / 2
            if let last = runs.last, x - last.upperBound <= gap {
                runs[runs.count - 1] = last.lowerBound...(x + 0.5)
            } else {
                runs.append(x...(x + 0.5))
            }
        }
        return runs
    }

    /// The header for `content`, 1,000 pt wide in light on a white card, drawn at 2x.
    static func drawn(_ content: ConversationHeaderContent) throws -> (ConversationHeaderView, PixelGrid) {
        let host = SurfaceHost(colour: SRGBValue(hex: 0xFFFFFF), size: CGSize(width: 1_000, height: ConversationHeaderView.height))
        host.appearance = NSAppearance(named: .aqua)
        let header = ConversationHeaderView()
        header.frame = host.bounds
        host.addSubview(header)
        header.show(content)
        header.layoutSubtreeIfNeeded()
        return (header, try PixelGrid(GalleryRenderer.bitmap(of: host)))
    }

    /// A private room's padlock is Slack's filled 13 x 15 pt padlock with its ink 5 pt before the name's.
    @Test func padlockIsSlacksAndSitsFivePointsBeforeTheName() throws {
        // Arrange
        let content = ConversationHeaderViewTests.room("!a")

        // Act
        let (header, grid) = try Self.drawn(content)
        let runs = Self.inkRuns(grid, rows: 10...40, from: header.star.convert(header.star.bounds, to: header).maxX + 2, to: 200, gap: 1)

        // Assert
        let padlock = try #require(runs.first)
        let name = try #require(runs.dropFirst().first)
        #expect(abs((padlock.upperBound - padlock.lowerBound) - 13) <= 0.5, "\(runs)")
        #expect(abs((name.lowerBound - padlock.upperBound) - 5) <= 0.5, "\(runs)")
    }

    /// The tab row's ink: the first symbol 25 pt from the leading edge, each label 6 pt after its symbol, 22 pt from a
    /// label to the next symbol, and the underline 8.5 pt past the selected tab's ink.
    @Test func tabsAreSpacedAsSlacks() throws {
        // Arrange
        let content = ConversationHeaderViewTests.room("!a")

        // Act
        let (header, grid) = try Self.drawn(content)
        let row = (ConversationHeaderView.height - 1 - ConversationHeaderView.tabCentreAboveHairline - 8)...(ConversationHeaderView.height - 6)
        let runs = Self.inkRuns(grid, rows: row, from: 0, to: 500, gap: 2.5)
        let tabs = header.tabs.map(\.frame)

        // Assert
        #expect(runs.count == 8, "\(runs)")
        #expect(abs(runs[0].lowerBound - 25) <= 0.5, "\(runs)")
        for tab in 0..<4 {
            #expect(abs((runs[2 * tab + 1].lowerBound - runs[2 * tab].upperBound) - 6) <= 1, "\(runs)")
            #expect(abs(runs[2 * tab].lowerBound - tabs[tab].minX) <= 0.5 && abs(runs[2 * tab + 1].upperBound - tabs[tab].maxX) <= 1, "\(runs) \(tabs)")
        }
        for tab in 0..<3 {
            #expect(abs((runs[2 * tab + 2].lowerBound - runs[2 * tab + 1].upperBound) - 22) <= 1, "\(runs)")
        }
        #expect(header.underline.frame.minX == tabs[0].minX - 8.5)
        #expect(header.underline.frame.maxX == tabs[0].maxX + 8.5)
    }

    /// The bell, Find, More, the member count and the unselected tabs take Slack's grey `headerGlyph`, not the label
    /// colour or the body text's, and the bell and Find are Slack's 17 pt.
    @Test func headerButtonsTakeSlacksGrey() throws {
        // Arrange
        let header = ConversationHeaderViewTests.header(showing: ConversationHeaderViewTests.room("!a", call: .menu(.enabled)))
        header.appearance = NSAppearance(named: .aqua)

        // Act
        func bytes(_ colour: NSColor?) -> [Int] {
            var values: [Int] = []
            header.effectiveAppearance.performAsCurrentDrawingAppearance {
                if let srgb = colour?.usingColorSpace(.sRGB) {
                    values = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].map { Int(($0 * 255).rounded()) }
                }
            }
            return values
        }
        let tints = [header.bell, header.find, header.more, header.callButton].map { bytes($0.contentTintColor) }
        let threads = try #require(header.tabs.dropFirst().first)
        let title = try AttributedString(threads.attributedTitle, including: \.appKit)
        let label = bytes(title.runs.first?.appKit.foregroundColor)

        // Assert
        let grey = [0x45, 0x45, 0x45]
        #expect(tints == [grey, grey, grey, grey])
        #expect(label == grey)
        #expect((header.bell.image?.size.height ?? 0) >= 20)
        #expect((header.find.image?.size.width ?? 0) >= 21)
        #expect(header.callButton.image?.size == SlackGlyph.headphones.size)
    }
}

/// The rail's places (DESIGN.md 3.3.4, as Slack's rail): every tile 36 pt and centred on x 36, the account tile at y 48,
/// the tabs on a 68 pt pitch from y 106, + 108 pt and the own avatar 60 pt above the window's bottom, read in window
/// coordinates (the rail starts at the band's foot, y 40).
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
            #expect(window(rail.accountTile.frame) == CGRect(x: 18, y: 48, width: 36, height: 36))
            #expect(tabs == [106, 174, 242].map { CGRect(x: 18, y: $0, width: 36, height: 36) })
            #expect(window(rail.createTile.frame) == CGRect(x: 18, y: height - 108, width: 36, height: 36))
            #expect(window(rail.profileTile.frame) == CGRect(x: 18, y: height - 60, width: 36, height: 36))
            #expect((rail.tabTiles + [rail.accountTile, rail.createTile, rail.profileTile]).allSatisfy { $0.frame.midX == 36 })
            #expect(rail.tabTiles.prefix(2).map { $0.image?.size } == [CGSize(width: 17, height: 17), CGSize(width: 17, height: 17)])
        }
    }

    /// The account tile and + read their labels through their cells too, where VoiceOver reaches a borderless button,
    /// and the own avatar reads the person's name.
    @Test func railTilesLabelTheirCells() {
        // Arrange
        let rail = Self.rail(windowHeight: 900)

        // Act
        rail.show(account: RailAccount(user: "@noor:example.org", server: "example.org", displayName: "Noor Haddad", locale: Locale(identifier: "en")))

        // Assert
        #expect(rail.accountTile.cell?.accessibilityLabel() == "@noor:example.org")
        #expect(rail.createTile.cell?.accessibilityLabel()?.isEmpty == false)
        #expect(rail.profileTile.cell?.accessibilityLabel() == "Noor Haddad")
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
/// field at the pane's leading corners: the two leading ones in Slack's container (its trailing side meets the
/// conversation), the top leading one alone edge to edge.
@MainActor
struct ListPaneClipTests {
    /// The clip rounds 6 pt corners and masks what it holds, the two leading ones in the container and the top leading one
    /// edge to edge.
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
        #expect(layer.cornerRadius == 6)
        #expect(floating == [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        #expect(edgeToEdge == .layerMinXMaxYCorner)
    }
}
