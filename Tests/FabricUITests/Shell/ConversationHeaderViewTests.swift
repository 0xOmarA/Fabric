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
        let glyph = try #require(header.more.image)

        // Act
        let ink = try Self.inkBounds(of: glyph)

        // Assert
        #expect(ink.height > ink.width * 2, "\(ink)")
        #expect(header.more.isBordered == false)
        #expect(header.bounds.width - header.more.frame.midX == 25)
        #expect(header.starCapsule.isHidden == false)
        #expect(person.starCapsule.isHidden)
    }

    /// The bounds of the pixels `image` draws, in pixels of a 4x bitmap.
    static func inkBounds(of image: NSImage) throws -> CGRect {
        let width = Int(image.size.width * 4), height = Int(image.size.height * 4)
        let made = unsafe NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let rep = try #require(made)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        var ink = CGRect.null
        for y in 0..<height {
            for x in 0..<width where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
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
