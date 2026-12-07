import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import FabricUI
import Testing

/// The conversation header's view (DESIGN.md C35, 3.7) as Slack's channel header: no glass, every button bare, every
/// button lands on whole points, the tabs go back to Messages for another conversation with Slack's overhanging
/// underline, the call split button follows its state, the bell follows the level, and a preview shows its name as
/// plain text.
@MainActor
struct ConversationHeaderViewTests {
    /// A room's header content with a facepile of `count` members, for the conversation `id`.
    static func room(
        _ id: String, count: Int = 12, tabs: HeaderTabs = .all, call: CallToolbarItem = .hidden, alerts: HeaderAlerts = .alerting
    ) -> ConversationHeaderContent {
        ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .off, notEncrypted: true, topic: "Weekly critique of the shell",
            members: HeaderMembers(
                faces: ["@ava:example.org", "@ben:example.org", "@maya:example.org"].map { AvatarContent.person($0) }, count: count),
            alerts: alerts, tabs: tabs, conversation: id, details: tabs == .all ? .offered : .none, find: tabs == .all, call: call)
    }

    /// VoiceOver reads each tab by its name, whatever glyph or selection it shows, and the star by Slack's wording.
    @Test func tabsAndStarSpeakTheirNames() {
        // Arrange
        let header = Self.header(showing: Self.room("!a"))

        // Act
        header.select(.threads)
        header.layoutSubtreeIfNeeded()

        // Assert
        #expect(header.tabs.map { $0.accessibilityLabel() } == ["Messages", "Threads", "Pins", "Files & links"])
        #expect(header.tabs.map { $0.cell?.accessibilityLabel() } == ["Messages", "Threads", "Pins", "Files & links"])
        #expect(header.tabs.allSatisfy { ($0.image?.accessibilityDescription ?? "").isEmpty })
        #expect(header.star.accessibilityLabel() == L10n.tooltipStarRoom())
    }

    /// While a conversation's facts are read its header holds the star's and the bell's places, empty: when they arrive
    /// the kind, the name, the call split button, Find and More stand where they stood, and the star and the bell take
    /// the held places; a header holding no place draws the name and the call button elsewhere.
    @Test func heldPlacesKeepEveryPartWhereItStands() {
        // Arrange
        let reading = ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .absent, notEncrypted: false, topic: nil, members: nil, alerts: .absent, tabs: .all,
            conversation: "!a", details: .none, call: .menu(.enabled), held: HeaderHeldPlaces(star: true, bell: true))
        let unheld = ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .absent, notEncrypted: false, topic: nil, members: nil, alerts: .absent, tabs: .all,
            conversation: "!a", details: .none, call: .menu(.enabled))
        let read = ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .off, notEncrypted: false, topic: nil, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!a", details: .offered, call: .menu(.enabled))

        // Act
        let header = Self.header(showing: reading)
        let before = (name: header.nameFrame.frame.minX, call: header.callBox.frame, find: header.find.frame, more: header.more.frame)
        let emptyPlaces = (star: header.star.isHidden, bell: header.bell.isHidden)
        header.show(read)
        header.layoutSubtreeIfNeeded()
        let after = (name: header.nameFrame.frame.minX, call: header.callBox.frame, find: header.find.frame, more: header.more.frame)
        let other = Self.header(showing: unheld)

        // Assert
        #expect(emptyPlaces.star && emptyPlaces.bell)
        #expect(!header.star.isHidden && !header.bell.isHidden)
        #expect(after.name == before.name)
        #expect(after.call == before.call)
        #expect(after.find == before.find)
        #expect(after.more == before.more)
        #expect(other.nameFrame.frame.minX < before.name)
        #expect(other.callBox.frame.minX > before.call.minX)
    }

    /// A header 1,000 pt wide showing `content`, laid out.
    static func header(showing content: ConversationHeaderContent) -> ConversationHeaderView {
        let header = ConversationHeaderView()
        header.frame = CGRect(x: 0, y: 0, width: 1_000, height: ConversationHeaderView.height)
        header.show(content)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// Every view in `view`'s tree.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Every glass view and glass container in `view`'s tree.
    static func glass(in view: NSView) -> [NSView] {
        view.subviews.flatMap { sub in (sub is NSGlassEffectView || sub is NSGlassEffectContainerView ? [sub] : []) + glass(in: sub) }
    }

    /// The header draws Slack's buttons: nothing in it is glass; a room's facepile and a one-to-one conversation's call
    /// split button are its only boxes, `HeaderButtonBox`es that draw no edge, as Slack's current header
    /// (`p-avatar_stack--no-outline`, `p-huddle_channel_header_button__container--polish`); the star, the bell, Find and
    /// More are bare buttons outside any box; and a conversation shown after another shows exactly its own boxes.
    @Test func headerBoxesOnlyTheFacepileAndTheCallButton() throws {
        // Arrange
        let room = Self.header(showing: Self.room("!room"))
        let person = ConversationHeaderContent(
            name: "Ava Chen", kind: .person(.person("@ava:example.org")), star: .off, notEncrypted: false,
            topic: nil, members: nil, alerts: .alerting, tabs: .all, conversation: "!dm", call: .menu(.enabled), callPeer: "Ava Chen")
        let switched = Self.header(showing: Self.room("!first"))

        // Act
        let shownBoxes = { (header: ConversationHeaderView) in
            [header.facepileBox, header.callBox].filter { !$0.isHidden }.map(ObjectIdentifier.init)
        }
        let roomBoxes = shownBoxes(room)
        switched.show(person)
        switched.layoutSubtreeIfNeeded()
        let personBoxes = shownBoxes(switched)
        let bare = [room.star, room.bell, room.find, room.more]

        // Assert
        #expect(Self.glass(in: room).isEmpty && Self.glass(in: switched).isEmpty)
        #expect(roomBoxes == [ObjectIdentifier(room.facepileBox)])
        #expect(personBoxes == [ObjectIdentifier(switched.callBox)])
        #expect(!room.facepileBox.drawsEdge && !switched.callBox.drawsEdge)
        #expect(bare.allSatisfy { button in !button.isBordered && room.subviews.contains(button) })
        #expect(room.trailingButtons.map(ObjectIdentifier.init) == [room.facepileBox, room.bell, room.find].map(ObjectIdentifier.init))
    }

    /// Drawn in light and in dark, the facepile and the call split button draw nothing round their contents, no edge
    /// and no fill, so the card's own colour shows through, as Slack's current header; nor do the star, the bell and
    /// Find round their glyphs, no tile, rim or fill.
    @Test(arguments: [DesignAppearance.light, .dark])
    func headerButtonsAreBareAsSlacks(_ appearance: DesignAppearance) throws {
        // Arrange
        let header = Self.header(showing: Self.room("!a", call: .menu(.enabled)))
        header.appearance = appearance.appearance
        header.layoutSubtreeIfNeeded()

        // Act
        let rep = try #require(header.bitmapImageRepForCachingDisplay(in: header.bounds))
        header.cacheDisplay(in: header.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / header.bounds.width
        func pixel(_ point: CGPoint) -> SRGBValue {
            let colour = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
            return SRGBValue(red: colour?.redComponent ?? 0, green: colour?.greenComponent ?? 0, blue: colour?.blueComponent ?? 0, alpha: colour?.alphaComponent ?? 0)
        }
        func ring(_ frame: CGRect) -> [CGPoint] {
            let left = frame.minX + 1
            let right = frame.maxX - 1.5
            let top = frame.minY + 1
            let bottom = frame.maxY - 1.5
            return [CGPoint(x: left, y: top), CGPoint(x: left, y: frame.midY), CGPoint(x: frame.midX, y: top), CGPoint(x: right, y: frame.midY), CGPoint(x: frame.midX, y: bottom)]
        }
        let boxes: [CGRect] = [header.facepileBox.frame, header.callBox.frame]
        let edgePoints: [CGPoint] = boxes.flatMap { [CGPoint(x: $0.minX + 0.5, y: $0.midY), CGPoint(x: $0.midX, y: $0.minY + 0.5)] }
        let edges = edgePoints.map(pixel)
        let insides = boxes.map { pixel(CGPoint(x: $0.minX + 2.5, y: $0.midY)) }
        let bareFrames: [CGRect] = [header.star.frame, header.bell.frame, header.find.frame]
        let bare = bareFrames.flatMap(ring).map(pixel)

        // Assert
        #expect(edges.allSatisfy { $0.alpha < 0.02 }, "\(edges)")
        #expect(insides.allSatisfy { $0.alpha < 0.02 }, "\(insides)")
        #expect(bare.allSatisfy { $0.alpha < 0.02 }, "\(bare)")
    }

    /// More is Slack's kebab: a plain button whose dots stand one above another (the ink drawn is taller than wide),
    /// centred 25 pt from the trailing edge; a one-to-one conversation shows no star, as Slack's DM header.
    @Test func moreIsAPlainVerticalEllipsis() throws {
        // Arrange
        let header = Self.header(showing: Self.room("!room"))
        let person = Self.header(
            showing: ConversationHeaderContent(
                name: "Ava Chen", kind: .person(.person("@ava:example.org")), star: .off, notEncrypted: false, topic: nil,
                members: nil, alerts: .alerting, tabs: .all, conversation: "!dm"))
        // Act
        let ink = try Self.inkBounds(of: header.more)

        // Assert
        #expect(ink.height > ink.width * 2, "\(ink)")
        #expect(header.more.isBordered == false)
        #expect(header.bounds.width - header.more.frame.midX == 25)
        #expect(header.star.isHidden == false)
        #expect(person.star.isHidden)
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

    /// Each trailing button is a whole number of points wide at whole points in the header, so the facepile's edge and
    /// its text land on pixels and a snapshot at the backing scale keeps its avatars and count (a 68.5 pt box did not).
    @Test func capsulesSitOnWholePoints() {
        // Arrange
        let counts = [2, 7, 12, 128, 1_204]

        // Act
        let frames = counts.flatMap { count in
            let header = Self.header(showing: Self.room("!room\(count)", count: count))
            return header.trailingButtons.map { $0.convert($0.bounds, to: header) }
        }

        // Assert
        #expect(frames.count == counts.count * 3)
        for frame in frames {
            #expect(frame.minX == frame.minX.rounded() && frame.width == frame.width.rounded() && frame.minY == frame.minY.rounded(), "\(frame)")
        }
    }

    /// Choosing Threads keeps Threads selected while the same conversation is shown again, and another conversation
    /// Mistake: a compact tab row hides readable labels even when they fit within the available width.
    @Test func theTabsKeepTheirLabelsWhenTheyFitAtCompactWidth() {
        // Arrange
        let lone = ConversationHeaderView()
        lone.frame = CGRect(x: 0, y: 0, width: 400, height: ConversationHeaderView.height)
        let several = ConversationHeaderView()
        several.frame = CGRect(x: 0, y: 0, width: 400, height: ConversationHeaderView.height)

        // Act
        lone.show(Self.room("!invite", tabs: .messagesOnly))
        lone.layoutSubtreeIfNeeded()
        several.show(Self.room("!room"))
        several.layoutSubtreeIfNeeded()

        // Assert
        #expect(lone.tabs[0].toolTip == nil, "the lone Messages tab is drawn as a glyph named only by its tooltip")
        #expect(several.tabs[0].toolTip == nil)
        #expect(several.tabs[1].toolTip == nil)
    }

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

    /// In a right-to-left language the header mirrors (DESIGN.md 3.0, C35): every part takes the place the left-to-right
    /// header gives it measured from the right edge, so the star sits at the right with the padlock and the name to its
    /// left, the tabs run from the right with Messages first and its underline under it, each tab's symbol to the right of
    /// its label, and the facepile, the bell, Find and More run to the left edge, More's glyph 25 pt from it.
    @Test func headerMirrorsForRightToLeft() throws {
        // Arrange
        let plain = Self.header(showing: Self.room("!room"))
        let header = ConversationHeaderView()
        header.userInterfaceLayoutDirection = .rightToLeft
        header.frame = CGRect(x: 0, y: 0, width: 1_000, height: ConversationHeaderView.height)
        header.show(Self.room("!room"))
        header.layoutSubtreeIfNeeded()
        func mirrored(_ rect: CGRect) -> CGRect {
            CGRect(x: 1_000 - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        }
        func frames(_ header: ConversationHeaderView) -> [CGRect] {
            [header.star, header.facepileBox, header.bell, header.find, header.more, header.topic, header.underline].map {
                $0.convert($0.bounds, to: header)
            } + header.tabs.map(\.frame) + [header.nameFrame.frame]
        }

        // Act
        let shown = frames(header)
        let expected = frames(plain).map(mirrored)
        let messages = try #require(header.tabs.first)
        let cell = try #require(messages.cell)
        let symbol = cell.imageRect(forBounds: messages.bounds)
        let label = cell.titleRect(forBounds: messages.bounds)

        // Assert
        #expect(shown == expected, "\(shown) against \(expected)")
        #expect(header.more.frame.midX == 25)
        #expect(header.star.frame.maxX > header.nameFrame.frame.maxX)
        #expect(header.tabs[0].frame.minX > header.tabs[1].frame.maxX)
        #expect(label.maxX <= symbol.minX && label.minX > -2 && symbol.maxX <= messages.bounds.maxX + 3, "\(symbol) \(label) in \(messages.bounds)")
    }

    /// A tab's label stays in its tab whatever direction its paragraph takes. In a right-to-left language every label's
    /// paragraph is laid out right to left, and measured that way in a wide box its ink lay at the box's far end, so the
    /// label was drawn thousands of points before its tab and the right-to-left window's tabs showed their symbols with
    /// no words; the conversation's name, measured the same way, left the header. Measured from its text's start, the
    /// label sits after its symbol inside its tab.
    @Test func tabLabelStaysInItsTabInARightToLeftParagraph() throws {
        // Arrange
        let header = Self.header(showing: Self.room("!room"))
        let tab = header.tabs[1]
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .rightToLeft
        paragraph.alignment = .natural
        let plain = try #require(tab.cell).titleRect(forBounds: tab.bounds)

        // Act
        let title = NSMutableAttributedString(attributedString: tab.attributedTitle)
        title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: title.length))
        tab.attributedTitle = title
        tab.sizeToFit()
        let label = try #require(tab.cell).titleRect(forBounds: tab.bounds)

        // Assert
        #expect(abs(label.minX - plain.minX) <= 1, "\(label) against \(plain)")
        #expect(label.minX >= 0 && label.maxX <= tab.bounds.maxX + 3, "\(label) in \(tab.bounds)")
    }

    /// The call split button shows only with a call to offer: ready with Slack's 28 pt headphones segment and the 20 pt
    /// chevron (48 pt, as Slack's huddle button), Join as Slack's Join pill with its chevron, and nothing where no call
    /// can be placed; its segment calls the window's call action.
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
        #expect(ready.callBox.isHidden == false)
        #expect(ready.callChevron.isHidden == false)
        #expect(ready.callButton.image?.accessibilityDescription?.isEmpty == false)
        #expect(ready.callBox.frame.width == 48)
        #expect(ready.callDivider.isHidden && ready.callChevron.frame.minX == ready.callButton.frame.maxX)
        #expect(!join.callChevron.isHidden)
        #expect(join.callButton.accessibilityLabel() == "Join")
        #expect(none.callBox.isHidden)
        #expect(pressed == 1)
    }

    /// While the conversation's call is under way the call button is Slack's green huddle button (`huddles/038`): a
    /// 68 x 32 pt `callActive` rounded rectangle of radius 8 on the buttons' centre line, Slack's outlined headphones
    /// (20 pt wide) in its 42 pt main segment whatever the call's media, a hairline at 42 pt, then the chevron, the fill
    /// drawing the button with no box edge round it; the ready button keeps its bare headphones and chevron, with no
    /// fill.
    @Test func inCallButtonIsSlacksGreenButtonWithTheCallsGlyph() {
        // Arrange
        let video = Self.header(showing: Self.room("!v", call: .join(JoinItem(purpose: .showCall, enablement: .enabled, video: true))))
        let voice = Self.header(showing: Self.room("!p", call: .join(JoinItem(purpose: .showCall, enablement: .enabled, video: false))))
        let join = Self.header(showing: Self.room("!j", call: .join(JoinItem(purpose: .answer, enablement: .enabled))))
        let ready = Self.header(showing: Self.room("!r", call: .menu(.enabled)))
        // Act
        let glyphs = [video.callButton.image, voice.callButton.image, join.joinGlyph.image].map { $0.map { (template: $0.isTemplate, width: $0.size.width) } }
        let fill = video.callFill.layer?.backgroundColor.map { FabricColor.components(of: NSColor(cgColor: $0) ?? .clear, in: .light) }
        let segments = (main: video.callButton.frame, divider: video.callDivider.frame, chevron: video.callChevron.frame)
        let centres = [video.callBox.frame.midY, ready.callBox.frame.midY, video.bell.frame.midY]

        // Assert
        #expect(glyphs.allSatisfy { $0?.template == true && $0?.width == ConversationHeaderView.inCallGlyph }, "\(glyphs)")
        #expect(!video.callFill.isHidden && [FabricColor.resolved(.callActive, in: .light), FabricColor.resolved(.callActive, in: .dark)].contains(fill))
        #expect(video.callButton.contentTintColor == FabricColor.color(.onPrimary))
        #expect(video.callBox.frame.size == CGSize(width: 68, height: 32) && video.callBox.cornerRadius == 8 && !video.callBox.drawsEdge)
        #expect(video.callFill.frame == CGRect(x: 0, y: 0, width: 68, height: 32) && video.callFill.layer?.cornerRadius == 8)
        #expect(segments.main == CGRect(x: 0, y: 0, width: 42, height: 32))
        #expect(!video.callDivider.isHidden && segments.divider.minX == 42 && segments.divider.width == 1)
        #expect(!video.callChevron.isHidden && video.callChevron.isEnabled && segments.chevron.minX == 43 && segments.chevron.maxX == 68)
        #expect(centres[0] == centres[1] && centres[0] == centres[2])
        let readySize = ready.callBox.frame.size
        #expect(ready.callFill.isHidden && !ready.callBox.drawsEdge && readySize == CGSize(width: 48, height: ConversationHeaderView.buttonSide))
    }

    /// While the call rings for the user the call button is Slack's Join pill (`huddles/039`), measured ink to ink: 32 pt
    /// tall, radius 8, in `callRingPill` mint with a 1 pt `callRingPillEdge` edge, the caller's 24 pt avatar 12 pt in,
    /// 11 pt to Slack's outlined headphones (20 pt), 8 pt to the count "1" (the caller, in the call), 11 pt to a green
    /// hairline and the 24 pt chevron segment, about Slack's 118 pt in all. The headphones, the count and the chevron
    /// take the pill's dark green ink, the chevron at full ink although it is disabled. Pressing the call segment, which
    /// spans the pill up to its hairline, or the avatar, calls the window's call action, which answers.
    @Test func joinIsSlacksMintPillWithTheCallersAvatar() throws {
        // Arrange
        let ava = AvatarContent.person("@ava:example.org")
        let content = ConversationHeaderContent(
            name: "Ava Chen", kind: .person(ava), star: .absent, notEncrypted: false, topic: nil, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!ava", call: .join(JoinItem(purpose: .answer, enablement: .enabled)), callPeer: "Ava Chen")
        let join = Self.header(showing: content)
        var pressed = 0
        join.onCall = { pressed += 1 }

        // Act
        let fill = try #require(join.callFill.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
        let edge = try #require(join.callFill.layer?.borderColor.flatMap { NSColor(cgColor: $0) })
        let appearance = DesignAppearance(join.effectiveAppearance)
        let ink = ConversationHeaderView.countInk(of: join.joinCount)
        let spacing = (
            avatar: join.joinGlyph.frame.minX - join.callAvatar.frame.maxX, count: join.joinCount.frame.minX + ink.minX - join.joinGlyph.frame.maxX,
            divider: join.callDivider.frame.minX - (join.joinCount.frame.minX + ink.maxX)
        )
        let inks = [join.joinGlyph.contentTintColor, join.joinCount.textColor, join.callChevron.contentTintColor].map { $0.map { FabricColor.components(of: $0, in: appearance) } }
        join.callButton.performClick(nil)

        // Assert
        #expect(FabricColor.components(of: fill, in: appearance) == FabricColor.resolved(.callRingPill, in: appearance))
        #expect(FabricColor.components(of: edge, in: appearance) == FabricColor.resolved(.callRingPillEdge, in: appearance))
        #expect(join.callFill.layer?.borderWidth == 1 && join.callFill.layer?.cornerRadius == 8 && !join.callFill.isHidden)
        #expect(join.callBox.frame.height == 32 && abs(join.callBox.frame.width - 118) <= 2, "\(join.callBox.frame)")
        #expect(!join.callAvatar.isHidden && join.callAvatar.frame == CGRect(x: 12, y: 4, width: 24, height: 24))
        #expect(join.joinCount.stringValue == "1" && !join.joinCount.isHidden && join.joinGlyph.frame.width == ConversationHeaderView.inCallGlyph)
        #expect(spacing.avatar == 11 && abs(spacing.count - 8) <= 0.5 && abs(spacing.divider - 11) <= 0.5, "\(spacing)")
        #expect(inks.allSatisfy { $0 == FabricColor.resolved(.callRingPillInk, in: appearance) }, "\(inks)")
        #expect((join.callChevron.cell as? NSButtonCell)?.imageDimsWhenDisabled == false)
        #expect(join.callButton.image == nil && join.callButton.frame == CGRect(x: 0, y: 0, width: join.callDivider.frame.minX, height: 32))
        #expect(!join.callDivider.isHidden && join.callDivider.frame.minX == join.callButton.frame.maxX)
        #expect(!join.callChevron.isHidden && join.callChevron.frame.width == 24 && join.callChevron.frame.maxX == join.callBox.frame.width)
        #expect(pressed == 1)
    }

    /// The Join pill draws the face of the person the call rings from, whatever the conversation's kind: after a
    /// one-to-one conversation's pill, a room's pill (a call rings in any room of two joined members) draws the room's
    /// other member, and a room's pill without that face a default avatar, never the face the previous pill drew.
    @Test func joinPillAvatarIsTheCallersInEveryKindOfConversation() {
        // Arrange
        let ava = AvatarContent.person("@ava:example.org")
        let ben = AvatarContent.person("@ben:example.org")
        let ringing = CallToolbarItem.join(JoinItem(purpose: .answer, enablement: .enabled))
        let direct = ConversationHeaderContent(
            name: "Ava Chen", kind: .person(ava), star: .absent, notEncrypted: false, topic: nil, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!ava", call: ringing, callPeer: "Ava Chen")
        let room = ConversationHeaderContent(
            name: "pairing", kind: .privateRoom, star: .off, notEncrypted: false, topic: nil, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!pair", call: ringing, callPeer: "@ben:example.org", callPeerFace: ben)
        let faceless = ConversationHeaderContent(
            name: "pairing", kind: .publicRoom, star: .off, notEncrypted: false, topic: nil, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!open", call: ringing, callPeer: "@cy:example.org")
        let header = Self.header(showing: direct)

        // Act
        let first = header.callAvatar.content
        header.show(room)
        let second = header.callAvatar.content
        header.show(faceless)
        let third = header.callAvatar.content

        // Assert
        #expect(first == ava)
        #expect(second == ben)
        #expect(third == .person("@cy:example.org"))
    }

    /// One helper scales Slack's headphones for every surface, its height rounded to the half point, so one width draws
    /// one glyph everywhere: the header's 20 pt in-call and Join headphones are the docked bar's.
    @Test func headphonesAtOneWidthAreOneSizeEverywhere() {
        // Arrange
        let inCall = Self.header(showing: Self.room("!v", call: .join(JoinItem(purpose: .showCall, enablement: .enabled))))
        let join = Self.header(showing: Self.room("!j", call: .join(JoinItem(purpose: .answer, enablement: .enabled))))
        let bar = CallCapsuleView(name: UserText("Ava Chen"), face: .person("@ava:example.org"), duration: "1:02") { _ in }

        // Act
        let sizes = [inCall.callButton.image?.size, join.joinGlyph.image?.size, bar.glyph.image?.size]

        // Assert
        #expect(SlackGlyph.headphones.size(width: 20) == CGSize(width: 20, height: 20.5))
        #expect(sizes.allSatisfy { $0 == SlackGlyph.headphones.size(width: 20) }, "\(sizes)")
    }

    /// The Join pill's chevron is drawn but disabled while the call rings, with Join enabled and with Join disabled
    /// offline: the call menu it would open holds only the placing items, all disabled while a call rings (3.25.1), so a
    /// click on it asks for no menu.
    @Test func joinPillChevronOffersNothingWhileTheCallRings() {
        // Arrange
        let ava = AvatarContent.person("@ava:example.org")
        let headers = [ItemEnablement.enabled, .disabled].map { enablement in
            Self.header(
                showing: ConversationHeaderContent(
                    name: "Ava Chen", kind: .person(ava), star: .absent, notEncrypted: false, topic: nil, members: nil, alerts: .alerting,
                    tabs: .all, conversation: "!ava", call: .join(JoinItem(purpose: .answer, enablement: enablement)), callPeer: "Ava Chen"))
        }
        var asked = 0
        for header in headers {
            header.callMenu = {
                asked += 1
                return nil
            }
        }

        // Act
        headers.forEach { $0.callChevron.performClick(nil) }

        // Assert
        #expect(headers.map(\.callChevron.isHidden) == [false, false])
        #expect(headers.map(\.callChevron.isEnabled) == [false, false])
        #expect(headers.map(\.callButton.isEnabled) == [true, false])
        #expect(asked == 0)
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

    /// B-119: the "Not encrypted" badge is part of the title it follows. A click on its words lands on the title's button,
    /// which opens the details where they are explained, and the button says the words; the badge is no element of its
    /// own that looks like a control and offers nothing (the critic's click opened nothing and changed nothing).
    @Test func theNotEncryptedBadgeIsPartOfTheTitle() throws {
        // Arrange
        let content = ConversationHeaderContent(
            name: "glass-experiments", kind: .publicRoom, star: .off, notEncrypted: true, topic: nil,
            members: HeaderMembers(faces: [.person("@ava:example.org")], count: 12), alerts: .alerting, tabs: .all,
            conversation: "!glass", details: .offered, find: true, call: .hidden)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_000, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content0 = try #require(window.contentView)
        let header = Self.header(showing: content)
        content0.addSubview(header)
        header.layoutSubtreeIfNeeded()
        var opened = 0
        header.onDetails = { opened += 1 }
        let badge = try #require(header.notEncryptedBadgeFrame)

        // Act
        let hit = content0.hitTest(header.convert(CGPoint(x: badge.midX, y: badge.midY), to: nil))
        let landsOnTitle = hit.map { $0 === header.titleButton || $0.isDescendant(of: header.titleButton) } ?? false
        if landsOnTitle {
            header.titleButton.performClick(nil)
        }
        let spoken = header.titleButton.accessibilityLabel() ?? ""
        let badgeElements = Self.descendants(of: header).filter { $0.isAccessibilityElement() && $0.accessibilityLabel() == L10n.headerNotEncrypted() }
        window.close()

        // Assert
        #expect(header.titleButton.frame.contains(badge), "title \(header.titleButton.frame), badge \(badge)")
        #expect(landsOnTitle, "the click lands on \(String(describing: hit))")
        #expect(opened == 1)
        #expect(spoken.contains(L10n.detailsNotEncrypted()), "\(spoken)")
        #expect(badgeElements.isEmpty)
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
            members: HeaderMembers(faces: [.person("@ava:example.org")], count: 12), alerts: .alerting, tabs: .all,
            conversation: "!glass", details: .offered, find: true, call: .hidden)
        let wide = Self.header(showing: content)
        let wideBadge = try #require(wide.notEncryptedBadgeFrame)
        let trailing = wide.trailingButtons.map { $0.convert($0.bounds, to: wide).minX }.filter { $0 > wideBadge.maxX }
        let capsulesLeading = try #require(trailing.min())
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

/// The header's ink as Slack's (channel-header/009 and /011 at 2x), read from the header drawn offscreen on a white
/// card: the padlock, the tabs' spacing and the buttons' grey.
@MainActor
struct HeaderInkTests {
    /// The columns, in points, where `grid` has ink (a pixel at least half covered: darker than `threshold` in green,
    /// 0.6 for the dark title ink on white, 0.7 for `headerSecondary`'s grey) between rows `rows` (points), as runs of
    /// columns no more than `gap` points apart.
    static func inkRuns(
        _ grid: PixelGrid, rows: ClosedRange<CGFloat>, from start: CGFloat, to end: CGFloat, gap: CGFloat, threshold: CGFloat = 0.6
    ) -> [ClosedRange<CGFloat>] {
        var runs: [ClosedRange<CGFloat>] = []
        let rowPixels = Int(rows.lowerBound * 2)...Int(rows.upperBound * 2)
        for column in Int(start * 2)..<Int(end * 2) where rowPixels.contains(where: { grid[x: column, y: $0].green < threshold }) {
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
    /// label to the next symbol, and the underline 8.5 pt past the selected tab's ink. Pins' count takes room only while
    /// it shows: with no count, 1, 9 and 10 pins Files starts 22 pt after Pins' ink (the lead's decision of 2026-11-24).
    @Test func tabsAreSpacedAsSlacks() throws {
        // Arrange
        let content = ConversationHeaderViewTests.room("!a")

        // Act
        let (header, grid) = try Self.drawn(content)
        let row = (ConversationHeaderView.height - 1 - ConversationHeaderView.tabCentreAboveHairline - 8)...(ConversationHeaderView.height - 6)
        let runs = Self.inkRuns(grid, rows: row, from: 0, to: 500, gap: 2.5)
        let tabs = header.tabs.map(\.frame)
        let pinCounts: [Int?] = [nil, 1, 9, 10]
        let fileGaps = pinCounts.map { count in
            header.pinCount = count
            header.layoutSubtreeIfNeeded()
            return header.tabs[3].frame.minX - header.tabs[2].frame.maxX
        }

        // Assert
        #expect(runs.count == 8, "\(runs)")
        #expect(abs(runs[0].lowerBound - 25) <= 0.5, "\(runs)")
        for tab in 0..<4 {
            #expect(abs((runs[2 * tab + 1].lowerBound - runs[2 * tab].upperBound) - 6) <= 1, "\(runs)")
            #expect(abs(runs[2 * tab].lowerBound - tabs[tab].minX) <= 1 && abs(runs[2 * tab + 1].upperBound - tabs[tab].maxX) <= 1, "\(runs) \(tabs)")
        }
        for tab in 0..<3 {
            #expect(abs((runs[2 * tab + 2].lowerBound - runs[2 * tab + 1].upperBound) - 22) <= 1, "\(runs)")
        }
        #expect(fileGaps.allSatisfy { abs($0 - 22) <= 1 }, "\(fileGaps)")
        #expect(header.underline.frame.minX == tabs[0].minX - 8.5)
        #expect(header.underline.frame.maxX == tabs[0].maxX + 8.5)
    }

    /// Each tab takes a click over the tab row's height, not only on its ink: 12 pt above and below the label's centre
    /// the header's hit test finds the tab (B-29, B-115: clicks 6 pt above and below Threads chose nothing).
    @Test func eachTabTakesClicksOverTheRowsHeight() throws {
        // Arrange
        let (header, _) = try Self.drawn(ConversationHeaderViewTests.room("!a"))
        let centre = ConversationHeaderView.height - 1 - ConversationHeaderView.tabCentreAboveHairline

        // Act
        var misses: [String] = []
        for tab in header.tabs where !tab.isHidden {
            for dy in [-12.0, 0, 12] {
                let point = CGPoint(x: tab.frame.midX, y: centre + dy)
                if header.hitTest(header.convert(point, to: nil)) !== tab {
                    misses.append("\(tab.title) at \(dy)")
                }
            }
        }

        // Assert
        #expect(misses.isEmpty, "\(misses)")
    }

    /// The bell's menu opens with its trailing edge on the bell's, into the window (A98: a 225 pt menu opened from the
    /// bell's leading edge hung 125 pt past the window's edge).
    @Test func theBellsMenuOpensIntoTheWindow() throws {
        // Arrange
        let (header, _) = try Self.drawn(ConversationHeaderViewTests.room("!a"))
        let bell = header.bell

        // Act
        let origin = ConversationHeaderView.menuOrigin(menuWidth: 225, under: bell)
        let menuMaxX = bell.convert(CGPoint(x: origin.x + 225, y: 0), to: header).x
        let bellMaxX = bell.convert(CGPoint(x: bell.bounds.maxX, y: 0), to: header).x

        // Assert
        #expect(abs(menuMaxX - bellMaxX) <= 0.5, "\(menuMaxX) vs \(bellMaxX)")
        #expect(menuMaxX <= header.bounds.maxX)
    }

    /// A pin that arrives while the pointer rests on Files does not move Files under it: the count waits until the
    /// pointer leaves the tabs, and then Pins shows it with the tabs spaced as before (B-21: Files moved 9 pt).
    @Test func aPinCountWaitsWhileThePointerRestsOnATab() throws {
        // Arrange
        let (header, _) = try Self.drawn(ConversationHeaderViewTests.room("!a"))
        let files = try #require(header.tabs[3] as? HeaderTabButton)
        let before = files.frame
        files.pointerHoverChanged(true)

        // Act
        header.pinCount = 1
        header.layoutSubtreeIfNeeded()
        let hovered = (frame: files.frame, shown: header.shownPinCount)
        files.pointerHoverChanged(false)
        header.layoutSubtreeIfNeeded()
        let left = (frame: files.frame, shown: header.shownPinCount, gap: files.frame.minX - header.tabs[2].frame.maxX)

        // Assert
        #expect(hovered.frame == before, "\(before) → \(hovered.frame)")
        #expect(hovered.shown == nil)
        #expect(left.shown == 1)
        #expect(left.frame.minX > before.minX, "\(left)")
        #expect(abs(left.gap - 22) <= 1, "\(left)")
    }

    /// The selected tab's 2 pt underline lies over the hairline, as Slack's (owner/02, channel-header/001): their bottom
    /// edges meet at the header's foot, the hairline's row under the tab is the underline's colour with no grey of the
    /// hairline below it, and the underline's top is 12 pt under the labels' baseline (the ink foot of "Threads", which
    /// has no descender).
    @Test func underlineLiesOverTheHairlineAsSlacks() throws {
        // Arrange
        let content = ConversationHeaderViewTests.room("!a")

        // Act
        let (header, grid) = try Self.drawn(content)
        let underline = header.underline.frame
        let row = (ConversationHeaderView.height - 1 - ConversationHeaderView.tabCentreAboveHairline - 8)...(ConversationHeaderView.height - 6)
        let runs = Self.inkRuns(grid, rows: row, from: 0, to: 500, gap: 2.5)
        let column = Int(underline.midX * 2)
        let foot = (0..<4).map { grid[x: column, y: Int(ConversationHeaderView.height * 2) - 1 - $0] }
        let labelsBottom = Int(underline.minY * 2) - 2
        var threadsFoot = 0
        if runs.count >= 4 {
            for x in Int(runs[3].lowerBound * 2)..<Int(runs[3].upperBound * 2) {
                for y in 0..<labelsBottom where grid[x: x, y: y].green < 0.6 {
                    threadsFoot = max(threadsFoot, y + 1)
                }
            }
        }

        // Assert
        try #require(runs.count >= 4, "\(runs)")
        #expect(underline.maxY == ConversationHeaderView.height)
        #expect(underline.height == 2)
        #expect(foot.allSatisfy { $0.deltaE(to: foot[0]) < 1 } && foot[0].green < 0.5, "\(foot.map { String($0.hex, radix: 16) })")
        #expect(abs(underline.minY - CGFloat(threadsFoot) / 2 - 12) <= 0.5, "\(underline) \(threadsFoot)")
    }

    /// A topic holding line breaks (`m.room.topic` may) draws on one line, as Slack's header does: the breaks become
    /// spaces, the field is one line high on the name's baseline and cut at its end, and the tooltip keeps the topic as
    /// written.
    @Test func multiLineTopicDrawsOnOneLine() throws {
        // Arrange
        let topic = "Weekly critique\nof the shell\r\n\n  and its cards"
        let content = ConversationHeaderContent(
            name: "design-review", kind: .privateRoom, star: .off, notEncrypted: false, topic: topic, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!a")
        let single = ConversationHeaderViewTests.header(showing: HeaderSlackTitleTests.room(name: "design-review", topic: "Weekly critique"))

        // Act
        let header = ConversationHeaderViewTests.header(showing: content)

        // Assert
        #expect(header.topic.stringValue == "Weekly critique of the shell and its cards")
        #expect(header.topic.toolTip == topic)
        #expect(!header.topic.isHidden)
        #expect(header.topic.frame.height == single.topic.frame.height)
        #expect(header.topic.frame.maxY <= ConversationHeaderView.titleRow)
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

    /// The bell is the one Slack's header gives the level, in one place: its ringing bell while every message alerts, ink
    /// 17 pt wide and tall and wider than the plain bell's; the plain bell for mentions and keywords; and the slashed
    /// bell while alerts are hidden.
    @Test func theBellIsSlacksForTheLevel() throws {
        // Arrange
        let levels: [HeaderAlerts] = [.ringing, .alerting, .hidden]

        // Act
        let headers = levels.map { ConversationHeaderViewTests.header(showing: ConversationHeaderViewTests.room("!room", alerts: $0)) }
        let bells = headers.map(\.bell)
        let rep = try #require(bells[0].bitmapImageRepForCachingDisplay(in: bells[0].bounds))
        let scale = CGFloat(rep.pixelsWide) / bells[0].bounds.width
        let inks = try bells.map { try ConversationHeaderViewTests.inkBounds(of: $0) }.map { CGSize(width: $0.width / scale, height: $0.height / scale) }

        // Assert
        #expect(bells[0].image?.size == CGSize(width: 17, height: 18))
        #expect(bells[0].image?.isTemplate == true)
        #expect(abs(inks[0].width - 17) <= 1 && abs(inks[0].height - 17) <= 1, "\(inks)")
        #expect(inks[0].width > inks[1].width, "\(inks)")
        #expect(bells.allSatisfy { !$0.isHidden && $0.image != nil && $0.frame == bells[1].frame })
    }
}

/// The header's title row and tabs drawn as Slack's current captures draw them: the topic after the title, a person's
/// avatar, name and chevron at owner/01's spacing, Slack's own tab glyphs and Bold labels, and Slack's presence marks.
@MainActor
struct HeaderSlackTitleTests {
    /// A header for a room named `name` with `topic`, without the badge (a room with encryption).
    static func room(name: String = "Product", topic: String?) -> ConversationHeaderContent {
        ConversationHeaderContent(
            name: name, kind: .privateRoom, star: .off, notEncrypted: false, topic: topic,
            members: HeaderMembers(faces: [.person("@ava:example.org")], count: 3), alerts: .alerting, tabs: .all, conversation: "!r")
    }

    /// A one-to-one conversation's header for `name`, its person a plain light photo so only the mark is coloured.
    static func person(_ name: String, presence: PresenceMark?) -> ConversationHeaderContent {
        let rep = try? GalleryRenderer.blankBitmap(size: CGSize(width: 24, height: 24))
        if let rep, let context = NSGraphicsContext(bitmapImageRep: rep) {
            context.cgContext.setFillColor(gray: 0.92, alpha: 1)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
        }
        let photo: AvatarContent = rep?.cgImage.map(AvatarContent.photo) ?? .person("@alice:example.org")
        return ConversationHeaderContent(
            name: name, kind: .person(photo), star: .absent, notEncrypted: false, topic: nil, members: nil, alerts: .alerting, tabs: .all,
            conversation: "!dm", kindPresence: presence)
    }

    /// The lowest row with ink in `columns` (points), within the title row.
    static func inkBottom(_ grid: PixelGrid, columns: ClosedRange<CGFloat>) -> CGFloat {
        var bottom = 0
        for column in Int(columns.lowerBound * 2)...Int(columns.upperBound * 2) {
            for row in 0..<Int(ConversationHeaderView.titleRow * 2) where grid[x: column, y: row].green < 0.6 {
                bottom = max(bottom, row)
            }
        }
        return CGFloat(bottom + 1) / 2
    }

    /// The topic follows the title as channel-header/005 draws it: its ink 12 pt after the chevron's, on the name's
    /// baseline, in 13 pt regular `headerSecondary`; a long topic is cut 12 pt before the buttons; a card under 600 pt
    /// or a room without a topic shows none. The title row's ink runs are the padlock, the name, the chevron and the
    /// topic's words; the grey topic is read at its own half coverage.
    @Test func topicFollowsTheTitleAsSlacks() throws {
        // Arrange
        let content = Self.room(topic: "Reviews of the window shell")
        let long = Self.room(topic: String(repeating: "Reviews of the window shell and its cards, ", count: 8))

        // Act
        let (header, grid) = try HeaderInkTests.drawn(content)
        let runs = HeaderInkTests.inkRuns(grid, rows: 12...38, from: header.star.convert(header.star.bounds, to: header).maxX + 2, to: 600, gap: 2.5)
        let font = header.topic.font
        var colour: UInt32?
        header.effectiveAppearance.performAsCurrentDrawingAppearance {
            colour = header.topic.textColor?.usingColorSpace(.sRGB).map { SRGBValue(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent).hex }
        }
        let longHeader = ConversationHeaderViewTests.header(showing: long)
        let buttons = longHeader.facepileBox.convert(longHeader.facepileBox.bounds, to: longHeader).minX
        let narrow = ConversationHeaderView()
        narrow.frame = CGRect(x: 0, y: 0, width: 560, height: ConversationHeaderView.height)
        narrow.show(content)
        narrow.layoutSubtreeIfNeeded()
        let bare = ConversationHeaderViewTests.header(showing: Self.room(topic: nil))

        // Assert
        try #require(runs.count >= 4, "\(runs)")
        let chevron = runs[2]
        let topicStart = try #require(HeaderInkTests.inkRuns(grid, rows: 12...38, from: chevron.upperBound + 1, to: 600, gap: 2.5, threshold: 0.7).first)
        #expect(abs((topicStart.lowerBound - chevron.upperBound) - 12) <= 0.75, "\(runs) \(topicStart)")
        #expect(abs(Self.inkBottom(grid, columns: topicStart) - Self.inkBottom(grid, columns: runs[1])) <= 0.5, "\(runs)")
        #expect(font?.pointSize == 13 && font?.fontName == "Lato-Regular", "\(String(describing: font))")
        #expect(colour == 0x616061)
        #expect(!longHeader.topic.isHidden && longHeader.topic.frame.maxX <= buttons - 12 + 0.5, "\(longHeader.topic.frame) \(buttons)")
        #expect(longHeader.topic.frame.width < longHeader.topic.fittingSize.width && longHeader.topic.lineBreakMode == .byTruncatingTail)
        #expect(narrow.topic.isHidden && bare.topic.isHidden)
    }

    /// A one-to-one conversation's title is spaced as owner/01's: the name's ink 6 pt after the avatar, and Slack's
    /// 6.5 pt chevron 6 pt after the name's ink.
    @Test func directHeaderSpacesAvatarNameAndChevronAsSlacks() throws {
        // Arrange
        let content = Self.person("Alice", presence: .online)

        // Act
        let (header, grid) = try HeaderInkTests.drawn(content)
        let avatar = try #require(header.subviews.first { $0 is AvatarView })
        let runs = HeaderInkTests.inkRuns(grid, rows: 12...38, from: avatar.frame.maxX + 0.5, to: 400, gap: 2.5)

        // Assert
        #expect(runs.count == 2, "\(runs)")
        let name = try #require(runs.first), chevron = try #require(runs.last)
        #expect(abs((name.lowerBound - avatar.frame.maxX) - 6) <= 0.5, "\(runs) \(avatar.frame)")
        #expect(abs((chevron.lowerBound - name.upperBound) - 6) <= 0.75, "\(runs)")
        #expect(abs((chevron.upperBound - chevron.lowerBound) - 6.5) <= 0.75, "\(runs)")
    }

    /// The header's person carries Slack's marks: a filled green dot in `presenceOnline` (owner/01) while online and a
    /// hollow grey ring while away (shell/030, owner/02), never the green ring.
    @Test func headerPresenceIsSlacksDotAndRing() throws {
        // Arrange
        func pixels(_ presence: PresenceMark) throws -> [UInt32] {
            let header = ConversationHeaderView()
            header.appearance = NSAppearance(named: .aqua)
            header.frame = CGRect(x: 0, y: 0, width: 1_000, height: ConversationHeaderView.height)
            header.show(Self.person("Alice", presence: presence))
            header.layoutSubtreeIfNeeded()
            let avatar = try #require(header.subviews.first { $0 is AvatarView })
            avatar.layoutSubtreeIfNeeded()
            let rep = try GalleryRenderer.blankBitmap(size: avatar.bounds.size)
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
            try #require(avatar.layer).render(in: context.cgContext)
            let grid = try PixelGrid(rep)
            return (0..<grid.height).flatMap { y in (0..<grid.width).map { x in grid[x: x, y: y] } }.filter { $0.alpha > 0.99 }.map(\.hex)
        }
        func near(_ colour: UInt32, _ target: UInt32) -> Bool {
            [16, 8, 0].allSatisfy { abs(Int((colour >> $0) & 0xFF) - Int((target >> $0) & 0xFF)) <= 4 }
        }

        // Act
        let online = try pixels(.online)
        let away = try pixels(.away)

        // Assert
        #expect(online.filter { near($0, 0x189E6C) }.count >= 12, "\(Set(online).map { String($0, radix: 16) }.sorted().prefix(40))")
        #expect(away.filter { near($0, 0x5F5E5F) }.count >= 8, "\(Set(away).map { String($0, radix: 16) }.sorted().prefix(40))")
        #expect(!away.contains { near($0, 0x189E6C) || near($0, 0x0A6E42) })
    }

    /// The tabs take Slack's own glyphs, a round Messages bubble with its tail at the bottom trailing corner and a
    /// tilted push-pin whose needle points there, and Bold labels selected or not, as channel-header/001.
    @Test func tabGlyphsAndLabelsAreSlacks() throws {
        // Arrange
        let header = ConversationHeaderViewTests.header(showing: Self.room(topic: nil))
        func ink(_ glyph: SlackGlyph) throws -> PixelGrid {
            let image = glyph.image(label: "")
            let host = NSImageView(frame: CGRect(origin: .zero, size: image.size))
            host.image = image
            host.imageScaling = .scaleNone
            return try PixelGrid(GalleryRenderer.bitmap(of: host))
        }

        // Act
        let glyphs = header.tabs.compactMap { ($0 as? HeaderTabButton)?.glyph }
        let bubble = try ink(.messagesFilled)
        let pin = try ink(.pin)
        let fonts = header.tabs.map { button in
            (try? AttributedString(button.attributedTitle, including: \.appKit))?.runs.first?.appKit.font?.fontName
        }

        // Assert
        #expect(glyphs == [.slack(.messagesFilled), HeaderTab.threads.glyph(selected: false), .slack(.pin), HeaderTab.files.glyph(selected: false)])
        #expect(SlackGlyph.messages.size == CGSize(width: 14, height: 14) && SlackGlyph.pin.size == CGSize(width: 13.5, height: 13.5))
        let last = bubble.width - 1
        #expect(bubble[x: last - 1, y: last - 1].alpha > 0.5, "the tail fills the bottom trailing corner")
        #expect(bubble[x: 1, y: last - 1].alpha < 0.1 && bubble[x: last - 1, y: 1].alpha < 0.1, "the other corners are round")
        let pinLast = pin.width - 1
        #expect((pinLast - 3...pinLast).contains { x in (pinLast - 3...pinLast).contains { pin[x: x, y: $0].alpha > 0.5 } }, "the needle's tip")
        #expect(!(0...3).contains { x in (pinLast - 3...pinLast).contains { pin[x: x, y: $0].alpha > 0.1 } }, "nothing at the bottom leading corner")
        #expect(fonts == Array(repeating: "Lato-Bold", count: 4), "\(fonts)")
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
            #expect(tabs == [109.5, 177.5, 245.5].map { CGRect(x: 18, y: $0, width: 36, height: 36) })
            #expect(window(rail.createTile.frame) == CGRect(x: 18, y: height - 112, width: 36, height: 36))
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
    /// The clip follows the two leading corners, then keeps only the top curve edge to edge.
    @Test func listPaneClipsItsContentToItsCorners() throws {
        // Arrange
        let options = DisplayOptionsSource.shared
        let state = FieldState(options: options)
        let field = FieldView(state: state, frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let content = NSViewController()
        content.view = NSView()
        let pane = ListPaneController(content: content, state: state, field: field)
        _ = pane.view
        pane.clip.frame = CGRect(x: 0, y: 0, width: 260, height: 400)
        let mask = try #require(pane.clip.layer?.mask as? CAShapeLayer)
        let nearTop = CGPoint(x: 1, y: 399)
        let nearBottom = CGPoint(x: 1, y: 1)

        // Act
        let floating = try #require(mask.path)
        pane.corners = .edgeToEdge
        let edgeToEdge = try #require(mask.path)

        // Assert
        #expect(content.view.isDescendant(of: pane.clip))
        #expect(!floating.contains(nearTop) && !floating.contains(nearBottom))
        #expect(!edgeToEdge.contains(nearTop) && edgeToEdge.contains(nearBottom))
        #expect(edgeToEdge.contains(CGPoint(x: 259, y: 399)))
    }
}
