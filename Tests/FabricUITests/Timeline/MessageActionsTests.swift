import AppKit
import FabricComponents
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

@testable import FabricPresentation

/// The message actions of DESIGN.md C49 to C54 and C65: the hover bar's cells follow the row's offered actions and are
/// absent, not disabled, where the row does not offer them; the pills wrap inside the text column and are buttons only
/// where the room's reaction facts allow; the message menu keeps Slack's order with its symbols; the replies bar says
/// "1 reply"; a quote follows its original's state; the thread card shows its root first.
@MainActor
struct MessageActionsTests {
    /// The message.
    static let message = try! EventId("$message:example.org")
    /// A thread root.
    static let root = try! EventId("$root:example.org")

    /// A header of `event` with `reactions`.
    static func header(_ event: EventId = message, reactions: [ReactionItem] = [], rooting: ThreadRooting = .mayRoot) throws -> EventHeader {
        var header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: reactions, thread: .none,
            authenticity: .notEncrypted)
        header.rooting = rooting
        return header
    }

    /// A message row of `header`.
    static func row(_ header: EventHeader, reply: ReplyMark = .none) -> TimelineItem {
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "hello"), mentions: DocumentMentions(users: [], room: .absent),
            reply: reply, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(header.event)), content: .message(item))
    }

    /// A row context in `thread`, with the room's rules not read and Forward…'s destinations as `forwarding` says.
    static func context(thread: ThreadSelection = .main, forwarding: ForwardReach = .unknown) -> TimelineRowContext {
        TimelineRowContext(
            backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"), forwarding: forwarding,
            thread: thread)
    }

    /// A message whose event ID, or whose room's ID, a server chose outside the identifier grammar (a newline) has no
    /// link, so its row offers no Copy Link, in the menu or to VoiceOver; the same message with well-formed IDs offers
    /// it (the owner's rule of 2026-11-17: a link is never made from bytes Fabric would not accept as an identifier).
    @Test func copyLinkIsOfferedOnlyForMessagesWithALink() throws {
        // Arrange
        let plain = Self.row(try Self.header())
        let malformed = Self.row(try Self.header(try EventId("$line\nbreak")))
        let room = try RoomId("!room:example.org")
        let malformedRoom = try RoomId("!line\nbreak:example.org")

        // Act
        let offered = TimelineRowAction.available(for: plain, capabilities: .member, room: .notRead, linkedRoom: room)
        let badEvent = TimelineRowAction.available(for: malformed, capabilities: .member, room: .notRead, linkedRoom: room)
        let badRoom = TimelineRowAction.available(for: plain, capabilities: .member, room: .notRead, linkedRoom: malformedRoom)

        // Assert
        #expect(offered.contains(.copyLink))
        #expect(!badEvent.contains(.copyLink))
        #expect(!badRoom.contains(.copyLink))
        #expect(badEvent.contains(.copy))
    }

    /// In the conversation a message offers Slack's cells in Slack's places, Add Reaction, Reply in Thread and Forward,
    /// then Reply in the place of Slack's Save and More (`message-actions/001`); the cells that need the room's rules are
    /// disabled while they are not read, Forward is not; in the thread card Reply in Thread is absent; a removed message,
    /// a related event's Reply in Thread and the New line have no such cells.
    @Test func hoverBarOffersExactlyTheRowsActionsAndOmitsTheRest() throws {
        // Arrange
        let plain = Self.row(try Self.header())
        let related = Self.row(try Self.header(rooting: .related))
        let removed = TimelineItem(id: .item(.event(Self.message)), content: .redacted(try Self.header()))
        let marker = TimelineItem(id: .readMarker, content: .readMarker)

        // Act
        let main = HoverBarCells.cells(for: plain, context: Self.context())
        let inCard = HoverBarCells.cells(for: plain, context: Self.context(thread: .thread(root: Self.root)))
        let relatedCells = HoverBarCells.cells(for: related, context: Self.context())
        let removedCells = HoverBarCells.cells(for: removed, context: Self.context())
        let markerCells = HoverBarCells.cells(for: marker, context: Self.context())

        // Assert
        #expect(main.cells == [.addReaction, .replyInThread, .forward, .reply, .more])
        #expect(main.disabled == [.addReaction, .reply, .replyInThread])
        #expect(!inCard.cells.contains(.replyInThread))
        #expect(inCard.cells.contains(.reply))
        #expect(!relatedCells.cells.contains(.replyInThread))
        #expect(removedCells.cells.isEmpty)
        #expect(markerCells.cells.isEmpty)
    }

    /// A message waiting for its keys and an undecryptable one offer no React in their menu, so their bar holds no emoji
    /// and no Add Reaction, only More; every cell the bar shows is an action the row's menu offers.
    @Test func hoverBarOffersNoReactionWhereTheMenuOffersNone() throws {
        // Arrange
        let waiting = TimelineItem(id: .item(.event(Self.message)), content: .awaitingDecryption(try Self.header()))
        let undecryptable = TimelineItem(id: .item(.event(Self.message)), content: .undecryptable(try Self.header(), .keyNotYetReceived))
        let context = Self.context()

        // Act
        let waitingCells = HoverBarCells.cells(for: waiting, context: context, recents: ["🎉"])
        let undecryptableCells = HoverBarCells.cells(for: undecryptable, context: context, recents: ["🎉"])
        let menu = TimelineRowAction.available(for: undecryptable, capabilities: context.capabilities, room: context.room, thread: context.thread)

        // Assert
        #expect(!menu.contains(.react))
        #expect(waitingCells.cells == [.more])
        #expect(undecryptableCells.cells == [.more])
    }

    /// The bar's emoji come from the recents, three at most, before the actions with a separator between the groups;
    /// More follows the actions with none, as Slack's ⋮ does (`message-actions/001`, `006`). The bar is Slack's 40 pt
    /// rectangle with 6 pt corners, not a capsule, of 32 pt cells, and More is the ellipsis turned upright.
    @Test func hoverBarShowsThreeRecentEmojiThenTheActions() throws {
        // Arrange
        let plain = Self.row(try Self.header())
        let bar = TimelineHoverBar()

        // Act
        let shown = HoverBarCells.cells(for: plain, context: Self.context(), recents: ["🎉", "👀", "✅", "🔥"])
        let separators = TimelineHoverBar.separatorPositions(of: shown.cells)
        bar.show(shown.cells, disabled: [])
        let more = try #require(bar.cellButtons.last?.image)

        // Assert
        #expect(shown.cells == [.emoji("🎉"), .emoji("👀"), .emoji("✅"), .addReaction, .replyInThread, .forward, .reply, .more])
        #expect(separators == [3])
        let expectedWidth: CGFloat = 8 + 8 * 32 + 9
        #expect(TimelineHoverBar.width(of: shown.cells) == expectedWidth)
        #expect(TimelineHoverBar.height == 40 && TimelineHoverBar.cellSide == 32 && TimelineHoverBar.cornerRadius == 6)
        #expect(more.size.height > more.size.width)
    }

    /// Forward is in the hover bar, the menu and the row's actions while a conversation qualifies or that is not read yet,
    /// enabled on a sent message, and absent from all three once none qualifies (DESIGN.md 3.8.5, D20).
    @Test func forwardIsAbsentWhenNoConversationQualifies() throws {
        // Arrange
        let plain = Self.row(try Self.header())
        let reachable = Self.context(forwarding: .reachable)
        let unreachable = Self.context(forwarding: .unreachable)

        // Act
        let offered = HoverBarCells.cells(for: plain, context: reachable)
        let unknown = HoverBarCells.cells(for: plain, context: Self.context())
        let withheld = HoverBarCells.cells(for: plain, context: unreachable)
        let menu = TimelineRowAction.available(for: plain, in: unreachable)
        let spoken = TimelineRowDescription(item: plain, context: unreachable).actions

        // Assert
        #expect(offered.cells.contains(.forward))
        #expect(!offered.disabled.contains(.forward))
        #expect(unknown.cells.contains(.forward))
        #expect(!withheld.cells.contains(.forward))
        #expect(!menu.contains(.forward))
        #expect(!spoken.contains(.forward))
        #expect(TimelineRowAction.available(for: plain, in: reachable).contains(.forward))
    }

    /// The recent reactions are the account's `m.recent_emoji` from the most recent, each value that draws as one emoji
    /// and qualified as a reaction key carries it ("❤" and "👍" take U+FE0F, a keycap and a ZWJ sequence take it after
    /// their base), once (a value and its qualified form take one place, the more recent one's), then Slack's ✅ 👀 🙌
    /// the account has not used; shortcodes, `mxc://` URIs, empty and multi-emoji values, a modifier or a regional
    /// indicator alone, "1" and a text-presentation sequence are skipped without taking a place; the list holds 16.
    @Test func recentReactionsAreTheAccountsEmojiThenSlacksDefaults() {
        // Arrange
        let stored = [
            "👍", "❤", ":tada:", "mxc://example.org/party", "❤️", "", "😂😂", "🏽", "🇫", "1", "❤\u{FE0E}", "#\u{20E3}", "❤\u{200D}🔥", "🇫🇷", "✅",
        ]
        let many = (0x1F600...0x1F613).compactMap(Unicode.Scalar.init).map { String($0) }

        // Act
        let none = RecentReactions.list(of: [])
        let mixed = RecentReactions.list(of: stored)
        let full = RecentReactions.list(of: many)

        // Assert
        #expect(none == ["✅", "👀", "🙌"].map(ReactionKey.outgoing))
        #expect(
            mixed == [
                ReactionKey.outgoing("👍"), "❤\u{FE0F}", "#\u{FE0F}\u{20E3}", "❤\u{FE0F}\u{200D}🔥", "🇫🇷", ReactionKey.outgoing("✅"),
                ReactionKey.outgoing("👀"), ReactionKey.outgoing("🙌"),
            ])
        #expect(full.count == RecentReactions.limit)
        #expect(full == Array(many.prefix(RecentReactions.limit)).map(ReactionKey.outgoing))
    }

    /// The bar leaves out a key the account gave and may not take back (C49) and draws an emoji the account gave pressed,
    /// each matched as the relations index groups keys: the account's "❤" leaves out the recents' "❤️", and its "👍" on
    /// its way draws the recents' qualified thumbs up pressed.
    @Test func hoverBarMatchesTheAccountsReactionsAsTheIndexGroupsKeys() throws {
        // Arrange
        let heart = ReactionItem(key: "❤", count: 1, own: .reacted(try EventId("$heart:example.org")))
        let thumbs = ReactionItem(key: "👍", count: 1, own: .sending(try TransactionId("txn-thumbs")))
        let item = Self.row(try Self.header(reactions: [heart, thumbs]))
        let recents = RecentReactions.list(of: ["❤️", "👍", "😂", "👀"])

        // Act
        let shown = HoverBarCells.cells(for: item, context: Self.context(), recents: recents)
        let pressed = HoverBarCells.given(shown.cells, on: item)

        // Assert
        let thumbsKey = ReactionKey.outgoing("👍")
        #expect(Array(shown.cells.prefix(4)) == [.emoji(thumbsKey), .emoji(ReactionKey.outgoing("😂")), .emoji(ReactionKey.outgoing("👀")), .addReaction])
        #expect(pressed == [thumbsKey])
    }

    /// The delete modal's Cancel and Delete are titled in Lato Bold 15 (`message-actions/036`): the font and every run
    /// of the attributed title AppKit and the render's sidecar read, not only what the buttons draw.
    @Test func deleteModalButtonsAreTitledInLatoBold() throws {
        // Arrange
        let card = DeleteMessageCardView(preview: MessagePreview(sender: "Noor", senderID: "@noor:example.org", time: "10:00 AM", text: "hello"))

        // Act
        let buttons = [card.cancelButton, card.deleteButton]
        let fonts = buttons.map { button in
            let runs = (try? AttributedString(button.attributedTitle, including: \.appKit))?.runs.map { run in
                run.appKit.font.map { "\($0.fontName) \($0.pointSize)" } ?? "none"
            }
            return (title: button.title, font: button.font.map { "\($0.fontName) \($0.pointSize)" }, runs: runs ?? [])
        }

        // Assert
        #expect(fonts.map(\.title) == ["Cancel", "Delete"])
        #expect(fonts.allSatisfy { $0.font == "Lato-Bold 15.0" }, "\(fonts)")
        #expect(fonts.allSatisfy { $0.runs == ["Lato-Bold 15.0"] }, "\(fonts)")
    }

    /// The bar's 1 pt `hairline` edge (Slack's #DDDDDD bar border, `message-actions/001`) is drawn by the glass's own
    /// content, as the cells are, so it lies over the glass: the content's top row holds the edge and the row 2 pt below
    /// it, above the cells, holds the card's surface, solid (V2N-21: nothing under the bar shows through).
    @Test func hoverBarEdgeIsTheGlassContentsHairline() throws {
        // Arrange
        let bar = TimelineHoverBar()
        bar.appearance = NSAppearance(named: .aqua)
        bar.show([.addReaction, .replyInThread, .more], disabled: [])
        bar.frame = NSRect(x: 0, y: 0, width: bar.width, height: TimelineHoverBar.height)
        bar.layoutSubtreeIfNeeded()
        let content = try #require(bar.subviews.compactMap { $0 as? NSGlassEffectView }.first?.contentView)

        // Act
        let rep = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let scale = rep.pixelsHigh / Int(TimelineHoverBar.height)
        let edge = rep.colorAt(x: rep.pixelsWide / 2, y: 0)?.usingColorSpace(.sRGB)
        let inside = rep.colorAt(x: rep.pixelsWide / 2, y: 2 * scale)?.usingColorSpace(.sRGB)
        /// The card's surface as the light appearance draws it.
        var surface: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { surface = FabricColor.color(.cardBackground).usingColorSpace(.sRGB) }

        // Assert
        #expect((edge?.alphaComponent ?? 0) > 0.1, "\(String(describing: edge))")
        #expect(inside?.alphaComponent == 1, "the inside is solid: \(String(describing: inside))")
        #expect(abs((inside?.redComponent ?? 0) - (surface?.redComponent ?? 1)) < 0.02, "the inside is the card's surface: \(String(describing: inside)), \(String(describing: surface))")
        #expect(abs((edge?.redComponent ?? 0) - (inside?.redComponent ?? 0)) > 0.03, "the edge stands out from the inside: \(String(describing: edge)), \(String(describing: inside))")
    }

    /// Pills follow each other 4 pt apart and wrap when the next does not fit; the Add Reaction slot is reserved at the
    /// end, so the row's height never changes when the pointer brings the pill.
    @Test func reactionPillsWrapInsideTheTextColumnWithTheAddSlotReserved() throws {
        // Arrange
        let reactions = ["🔥", "👀", "🎉", "✅"].map { ReactionItem(key: $0, count: 3, own: .none) }

        // Act
        let wide = try #require(RowInteractionsLayout.reactions(reactions, textWidth: 1000))
        let first = try #require(wide.pills.first?.frame)
        let following = try #require(wide.pills.dropFirst().first?.frame)
        let narrow = try #require(RowInteractionsLayout.reactions(reactions, textWidth: first.width * 2 + 4))

        // Assert
        #expect(wide.pills.count == 4)
        #expect(wide.pills.allSatisfy { $0.frame.minY == 0 })
        #expect(following.minX == first.maxX + 4)
        #expect(wide.addSlot?.width == 34)
        #expect(wide.addSlot?.minY == 0)
        #expect(narrow.pills.map(\.frame.minY) == [0, 0, 28, 28])
        #expect(narrow.addSlot?.minY == 56)
        #expect(narrow.height == 80)
    }

    /// Others' pills are buttons only while adding is allowed; the account's confirmed pill only while taking back is
    /// allowed; a pill still sending can always be cancelled.
    @Test func pillsAreButtonsOnlyWhereTheReactionFactsAllow() throws {
        // Arrange
        let others = ReactionItem(key: "🔥", count: 2, own: .none)
        let own = ReactionItem(key: "👍", count: 1, own: .reacted(try EventId("$annotation:example.org")))
        let sending = ReactionItem(key: "🎉", count: 1, own: .sending(try TransactionId("txn")))
        let addingOnly = ReactionGating(adding: .allowed, takingBack: .denied)
        let unknown = ReactionGating(adding: .unknown, takingBack: .unknown)

        // Act
        let addingOnlyButtons = [others, own, sending].map(addingOnly.pillIsButton)
        let unknownButtons = [others, own, sending].map(unknown.pillIsButton)

        // Assert
        #expect(addingOnlyButtons == [true, false, true])
        #expect(unknownButtons == [false, false, true])
    }

    /// The message menu's groups follow Slack's order (C65, `message-actions/015`): Edit message first, Copy link before
    /// Copy message, Pin, and "Delete message…" alone at the bottom, destructive (red on the card); its words are Slack's
    /// sentence case and its keys Slack's single keys, as the card shows them; every item has its symbol.
    @Test func messageMenuOrderAndSymbols() throws {
        // Arrange
        let actions: [TimelineRowAction] = [.delete, .unpin, .copyLink, .viewSource, .forward, .copy, .edit, .replyInThread, .reply, .react]

        // Act
        let groups = MessageMenu.groups(of: actions)
        let menu = try #require(MessageMenu.menu(of: actions, target: NSObject(), selector: #selector(NSObject.copy)) { $0 })
        let items = menu.items.filter { !$0.isSeparatorItem }

        // Assert
        #expect(groups.map { $0.map(\.action) } == [[.edit], [.react, .replyInThread, .reply, .forward], [.copyLink, .copy], [.unpin], [.viewSource], [.delete]])
        #expect(
            items.map { MenuCardLayout.words(of: $0).title } == [
                "Edit message", "Add reaction…", "Reply in thread", "Reply", "Forward message…", "Copy link", "Copy message", "Unpin from conversation",
                "View source", "Delete message…",
            ])
        #expect(items.map { MenuCardLayout.hint(of: $0) } == ["E", "R", "T", nil, "F", "L", "⌘C", "P", nil, "delete"])
        #expect(groups.last?.last?.destructive == true)
        #expect(items.last?.identifier == MenuCard.destructive && items.dropLast().allSatisfy { $0.identifier != MenuCard.destructive })
        #expect(menu.items.filter(\.isSeparatorItem).count == 5)
        #expect(items.allSatisfy { $0.image != nil })
    }

    /// One reply reads "1 reply"; more read the count; a count the server knows more of reads "12+ replies".
    @Test func repliesBarCountWords() {
        // Arrange
        let counts = [ThreadReplyCount.exact(1), .exact(4), .approximate(atLeast: 12)]

        // Act
        let words = counts.map(RowInteractionsLayout.repliesText)

        // Assert
        #expect(words == ["1 reply", "4 replies", "12+ replies"])
    }

    /// The quote of a removed original says so with the trash symbol; of an original not loaded, that it is not loaded;
    /// of a message, its first line, and the context names its sender.
    @Test func quoteFollowsTheOriginalsState() throws {
        // Arrange
        let removed = ReplyQuote(event: Self.root, target: .shown(.redacted(try Self.header(Self.root))))
        let missing = ReplyQuote(event: Self.root, target: .missing(.fetching))
        let original = Self.row(try Self.header(Self.root))
        let shown = ReplyQuote(event: Self.root, target: .shown(original.content))

        // Act
        let removedWords = ReplyQuoteText.of(removed, context: Self.context())
        let missingWords = ReplyQuoteText.of(missing, context: Self.context())
        let shownWords = ReplyQuoteText.of(shown, context: Self.context())

        // Assert
        #expect(removedWords.line == "Message removed")
        #expect(removedWords.symbol == .trash)
        #expect(removedWords.style == .state)
        #expect(missingWords.line == "Original message not loaded")
        #expect(missingWords.context == "replied to a message")
        #expect(shownWords.line == "hello")
        #expect(shownWords.context.filter { $0 != "\u{2068}" && $0 != "\u{2069}" } == "replied to Alice")
        #expect(shownWords.style == .plain)
    }

    /// A quote of someone the account blocked names no one, says only that its sender is blocked and leads nowhere; a
    /// quote of anyone else leads to its original.
    @Test func quoteOfABlockedSenderNamesNoOneAndLeadsNowhere() throws {
        // Arrange
        let blocked = ReplyQuote(event: Self.root, target: .blocked)
        let shown = ReplyQuote(event: Self.root, target: .shown(Self.row(try Self.header(Self.root)).content))

        // Act
        let blockedWords = ReplyQuoteText.of(blocked, context: Self.context())
        let shownWords = ReplyQuoteText.of(shown, context: Self.context())

        // Assert
        #expect(blockedWords.name == nil)
        #expect(blockedWords.context == "replied to a message")
        #expect(blockedWords.line == "Message from someone you blocked")
        #expect(blockedWords.style == .state)
        #expect(!blockedWords.opensOriginal)
        #expect(shownWords.opensOriginal)
    }

    /// Before the thread window's first read the card shows the root it was opened from; once read, the window's own
    /// root, which follows the store, or none when the store does not hold it.
    @Test func threadCardShowsTheWindowsRootOnceRead() throws {
        // Arrange
        let opening = Self.row(try Self.header(Self.root))
        let live = Self.row(try Self.header(Self.root, reactions: [ReactionItem(key: "👍", count: 1, own: .none)]))

        // Act
        let beforeRead = ThreadCardRows.root(.notRead, opening: opening)
        let afterRead = ThreadCardRows.root(.read(live), opening: opening)
        let notHeld = ThreadCardRows.root(.read(nil), opening: opening)

        // Assert
        #expect(beforeRead == opening)
        #expect(afterRead == live)
        #expect(notHeld == nil)
    }

    /// The thread card shows the root it was opened from first while the thread's rows do not hold it, and never twice.
    @Test func threadCardShowsItsRootFirstAndOnce() throws {
        // Arrange
        let root = Self.row(try Self.header(Self.root))
        let reply = Self.row(try Self.header())

        // Act
        let withoutRoot = ThreadCardRows.rows([reply], root: root)
        let withRoot = ThreadCardRows.rows([root, reply], root: root)

        // Assert
        #expect(withoutRoot.map(\.id) == [root.id, reply.id])
        #expect(withRoot.map(\.id) == [root.id, reply.id])
    }
}

/// The hover bar and the row tints in a timeline over a store (DESIGN.md C40, C51): the bar's emoji follow the window's
/// recent reactions, and the open thread root draws its bar.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageActionsTimelineTests {
    /// A hovered row's bar opens with the first three of the window's recent reactions (C51): Slack's ✅ 👀 🙌 while the
    /// account has none, the account's own once its `m.recent_emoji` is read, in its order and skipping what does not
    /// draw as one emoji; the next hover follows a change of the recents.
    @Test func hoverBarShowsTheWindowsRecentReactionsFirst() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!recents:example.org")
        try await store.join(room, name: "Recents", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync([ListsMessage("$r1", in: room, from: ListsStore.alice, body: "hello", at: 1_700_000_101_000)])
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let row = try #require(window.rowViews().values.first { $0.item?.id == .item(.event(try EventId("$r1"))) })
        let reactions = window.timeline.environment.reactions

        // Act
        row.setHovering(true)
        let defaults = window.timeline.hoverBar.cells
        row.setHovering(false)
        reactions.recent = ["🎉", "mxc://example.org/party", "👍", "🎉", "😂", "🔥"]
        row.setHovering(true)
        let recents = window.timeline.hoverBar.cells
        let width = window.timeline.hoverBar.frame.width
        row.setHovering(false)
        window.close()
        await store.release()

        // Assert
        let emoji = { (keys: [String]) in keys.map { TimelineHoverBar.Cell.emoji(ReactionKey.outgoing($0)) } }
        #expect(Array(defaults.prefix(4)) == emoji(RecentReactions.defaults) + [.addReaction], "\(defaults)")
        #expect(Array(recents.prefix(4)) == emoji(["🎉", "👍", "😂"]) + [.addReaction], "\(recents)")
        #expect(TimelineHoverBar.separatorPositions(of: recents) == [3])
        #expect(width == TimelineHoverBar.width(of: recents))
    }

    /// The root of the thread open beside the conversation draws its 3 pt `threadRootBar` along the row's leading edge
    /// with its tint (C40, G19), in the row's appearance, light and dark, at the right edge in a right-to-left language;
    /// the jump flash's bar takes its place while it flashes, and closing the thread takes it away.
    @Test func openThreadRootDrawsItsBarAtTheLeadingEdge() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!thread:example.org")
        let root = try EventId("$root1")
        try await store.join(room, name: "Thread", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync([ListsMessage("$root1", in: room, from: ListsStore.alice, body: "the root", at: 1_700_000_101_000)])
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let row = try #require(window.rowViews().values.first { $0.item?.id == .item(.event(root)) })

        // Act
        let closedBefore = row.threadRootBar
        window.timeline.openThreadRoot = root
        var bars: [DesignAppearance: (colour: CGColor, frame: CGRect)] = [:]
        for (name, appearance) in [(NSAppearance.Name.aqua, DesignAppearance.light), (.darkAqua, .dark)] {
            window.window.appearance = NSAppearance(named: name)
            row.needsLayout = true
            row.layoutSubtreeIfNeeded()
            bars[appearance] = row.threadRootBar
        }
        row.userInterfaceLayoutDirection = .rightToLeft
        row.layoutSubtreeIfNeeded()
        let mirrored = row.threadRootBar?.frame
        row.userInterfaceLayoutDirection = .leftToRight
        row.layoutSubtreeIfNeeded()
        row.showJump(.flashing, marks: [], options: DisplayOptionsSource.shared.options)
        let whileFlashing = (bar: row.threadRootBar, jump: row.showsJumpBar)
        row.showJump(nil, marks: [], options: DisplayOptionsSource.shared.options)
        let afterFlash = row.threadRootBar
        window.timeline.openThreadRoot = nil
        let closed = row.threadRootBar
        let height = row.bounds.height
        let rowWidth = row.bounds.width
        window.close()
        await store.release()

        // Assert
        #expect(closedBefore == nil)
        for appearance in [DesignAppearance.light, .dark] {
            let bar = try #require(bars[appearance], "\(appearance)")
            let drawn = try #require(NSColor(cgColor: bar.colour)?.usingColorSpace(.sRGB))
            let expected = FabricColor.resolved(.threadRootBar, in: appearance)
            #expect(abs(drawn.redComponent - expected.red) < 0.01 && abs(drawn.blueComponent - expected.blue) < 0.01, "\(appearance) \(drawn)")
            #expect(abs(drawn.alphaComponent - expected.alpha) < 0.01, "\(appearance) \(drawn)")
            #expect(bar.frame == CGRect(x: 0, y: 0, width: 3, height: height), "\(bar.frame)")
        }
        #expect(mirrored == CGRect(x: rowWidth - 3, y: 0, width: 3, height: height))
        #expect(whileFlashing.bar == nil && whileFlashing.jump)
        #expect(afterFlash != nil)
        #expect(closed == nil)
    }
}
