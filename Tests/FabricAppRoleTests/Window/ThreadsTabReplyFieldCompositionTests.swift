import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import FabricTextLayout
import FabricUI
import Testing

/// The owner's reports of 2026-11-24 and 2026-12-05 on the Threads cards: the reply box stood apart from the avatars'
/// edge and closer to the last reply than Slack's. In Slack's Threads view (the reference Slack, 2026-12-05) the card
/// pads its messages and its message input 20 px inside its 1 px edge, so the box's sides stand on the avatars' edge,
/// 8 px under the last reply; every card shows the whole message box at rest, and clicking it only focuses it, so the
/// box keeps its frame and the space above and below it.
/// A card is laid out idle and live in one window at two widths, and every frame is read in the turn the box goes live.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabReplyFieldCompositionTests {
    /// The field's frame and gaps are the same idle and live, its sides on the avatars' edge at the card's content inset
    /// and 8 pt under the last reply, and the card's rows below it are in their places in the same turn (no animated
    /// height).
    @Test(arguments: [1200.0, 820.0])
    func theReplyFieldKeepsItsEdgesWhenItGoesLive(width: Double) async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: width, height: 800))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        let root = ThreadsTabCardsCompositionTests.older
        let idle = try Self.card(of: root, in: list, live: false)

        list.reply(in: root)
        let live = try Self.card(of: root, in: list, live: true)
        await open.close()

        for card in [idle, live] {
            #expect(abs(card.field.minX - card.avatar.minX) <= 0.5, "field \(card.field), avatar \(card.avatar)")
            #expect(abs(card.field.minX - ActivityCardGeometry.threadContentInset) <= 0.5, "field \(card.field)")
            #expect(abs(card.above - ThreadCardReplyMetrics.topGap) <= 0.5, "space above \(card.above)")
            #expect(abs((card.width - card.field.maxX) - card.field.minX) <= 0.5, "field \(card.field) in \(card.width)")
            #expect(card.rowsInPlace, "a row view below the field is not where the table puts its row")
        }
        #expect(abs(live.field.minY - idle.field.minY) <= 0.5, "idle \(idle.field), live \(live.field)")
        #expect(abs(live.above - idle.above) <= 0.5, "space above: idle \(idle.above), live \(live.above)")
        #expect(abs(live.below - idle.below) <= 0.5, "space below: idle \(idle.below), live \(live.below)")
        #expect(abs(live.field.height - idle.field.height) <= 0.5, "idle \(idle.field), live \(live.field)")
    }

    /// A card's insides stand where Slack's Threads view puts them (the reference Slack, 2026-12-05): the root's avatar
    /// 21 pt from the card's top and from its edge (20 px of padding inside the 1 px edge), the root's words 65 pt in,
    /// and the box at rest 25 pt above the card's bottom (the 24 px typing line and the edge).
    @Test func aCardsRootAndBoxStandWhereSlacksDo() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        _ = await open.scene.rest()
        let root = ThreadsTabCardsCompositionTests.older
        let table = list.table

        let top = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .top })
        let bottom = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .bottom })
        let rootRow = try #require(table.rowView(atRow: top + 1, makeIfNecessary: true) as? TimelineRowView)
        rootRow.layoutSubtreeIfNeeded()
        let avatarView = try #require(TestViews.descendants(of: rootRow).first { String(describing: type(of: $0)) == "AvatarView" })
        let avatar = avatarView.convert(avatarView.bounds, to: table)
        let words = rootRow.textView.convert(rootRow.textView.bounds, to: table)
        let field = try Self.card(of: root, in: list, live: false).field
        let cardTop = table.rect(ofRow: top).minY
        let cardBottom = table.rect(ofRow: bottom).maxY
        await open.close()

        #expect(abs(avatar.minX - 21) <= 0.5 && abs(avatar.minY - cardTop - 21) <= 0.5, "avatar \(avatar), card top \(cardTop)")
        #expect(abs(words.minX - 65) <= 0.5, "words \(words)")
        #expect(abs(cardBottom - field.maxY - 25) <= 0.5, "box \(field), card bottom \(cardBottom)")
    }

    @Test func aSecondReplyKeepsTheFirstDraftVisibleAndItsPencilWorks() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        let other = ThreadsTabCardsCompositionTests.older
        list.reply(in: root)
        _ = await open.scene.rest()
        let editor = try #require(list.replyComposer?.textView)
        editor.insertText("Wednesday\nor Friday?", replacementRange: editor.selectedRange())
        _ = await open.scene.rest()
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let height = list.table.rect(ofRow: index).height

        list.reply(in: other)
        _ = await open.scene.rest()
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let box = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        let target = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadReplyRestButton }.first { !$0.isHidden })
        let preview = try #require(box.surface.restingDraft?.view)

        #expect(preview.string == "Wednesday\nor Friday?")
        #expect(!preview.isEditable && !preview.isSelectable)
        #expect(box.surface.placeholderField.isHidden)
        #expect(!preview.drawsBackground)
        #expect(list.table.rect(ofRow: index).height == height)
        #expect(target.toolTip == nil)
        #expect(list.replyComposer?.textView.string == "")
        let active = try #require(list.replyComposer?.textView)
        active.insertText("A second answer", replacementRange: active.selectedRange())
        let word = NSRange(location: 2, length: 6)
        active.setSelectedRange(word)
        let original = active.typography.pointSize
        open.window.perform(.bigger)
        _ = await open.scene.rest()
        #expect(active.typography.pointSize > original)
        #expect(preview.typography.pointSize == active.typography.pointSize)
        #expect(active.selectedRange() == word)
        #expect(active.string == "A second answer")
        open.window.perform(.actualSize)
        _ = await open.scene.rest()
        let pencil = box.surface.draftsButton
        let point = pencil.convert(CGPoint(x: pencil.bounds.midX, y: pencil.bounds.midY), to: list.table)
        #expect(row.hitTest(point) === pencil)
        #expect(pencil.isEnabled)
        pencil.performClick(nil)
        _ = await open.scene.rest()
        #expect(open.window.draftsPage != nil)
        await open.close()
    }

    @Test func changingTheOpenThreadKeepsTheNextCardStillAndItsDraftIntact() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let window = try #require(open.window.window)
        window.setContentSize(CGSize(width: 1380, height: 868))
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let first = ThreadsTabCardsCompositionTests.newer
        let second = ThreadsTabCardsCompositionTests.older
        list.openThread(first)
        await open.scene.settle { open.window.threadCard.content?.root == first }
        let panel = try #require(open.window.threadCard.composer)
        let file = ComposerAttachment.file(URL(fileURLWithPath: "/review-notes.txt"))
        panel.attach([file])
        let message = "Meet at four\nPlease bring the proofs."
        let hour = NSRange(location: 8, length: 4)
        panel.textView.insertText(message, replacementRange: panel.textView.selectedRange())
        panel.textView.setSelectedRange(hour)
        _ = await open.scene.rest()
        let index = try #require(list.rows.firstIndex { $0.item?.shownEvent == second })
        let before = list.table.rect(ofRow: index).minY
        list.openThread(second)
        await open.scene.settle { open.window.threadCard.content?.root == second }
        _ = await open.scene.rest()
        #expect(list.table.rect(ofRow: index).minY == before)
        let slot = try #require(list.rows.firstIndex { $0.id.root == first && $0.id.place == .reply })
        let row = try #require(list.table.rowView(atRow: slot, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let controls = TestViews.descendants(of: row)
        let box = try #require(controls.compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        #expect(box.surface.placeholderField.stringValue.contains("review-notes.txt"))
        let resume = try #require(controls.compactMap { $0 as? ThreadReplyRestButton }.first { !$0.isHidden })
        #expect(resume.accessibilityLabel()?.contains("review-notes.txt") == true)
        #expect(resume.accessibilityLabel()?.contains("bring the proofs") == true)
        resume.performClick(nil)
        let resumed = try #require(list.replyComposer)
        #expect(resumed.textView.string == message && resumed.textView.selectedRange() == hour)
        #expect(resumed.attachments == [file])
        await open.close()
    }

    /// Returning to a cached zoom level must update the message ink, row heights
    /// and draft together. A changed composer alone can mask a stale conversation.
    @Test func resettingZoomRestoresTheMessageAboveAReply() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        list.reply(in: root)
        let editor = try #require(list.replyComposer?.textView)
        editor.insertText("Still here", replacementRange: editor.selectedRange())
        _ = await open.scene.rest()
        let index = try #require(list.rows.firstIndex { $0.item?.shownEvent == root })
        let reply = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        func measure() throws -> (text: CGFloat, reply: CGFloat) {
            let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
            let text = try #require(row.textView.text)
            return (CGFloat(text.size.height), list.table.rect(ofRow: reply).minY)
        }
        let original = try measure()

        for _ in 0..<4 { open.window.perform(.bigger) }
        _ = await open.scene.rest()
        let larger = try measure()
        open.window.perform(.actualSize)
        _ = await open.scene.rest()
        let restored = try measure()

        #expect(larger.text > original.text && larger.reply > original.reply)
        #expect(restored.text == original.text)
        #expect(restored.reply == original.reply)
        #expect(editor.string == "Still here")
        await open.close()
    }

    /// Resume before the next key, even if there's been no run loop turn since leaving the draft.
    @Test func switchingRepliesInOneTurnKeepsEditingPositionAndBlankLines() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        let other = ThreadsTabCardsCompositionTests.older
        list.reply(in: root)
        _ = await open.scene.rest()
        let editor = try #require(list.replyComposer?.textView)
        editor.insertText("Meet at four\n\n", replacementRange: editor.selectedRange())
        let hour = NSRange(location: 8, length: 4)
        editor.setSelectedRange(hour)

        list.reply(in: other)
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        let box = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })

        #expect(box.surface.restingDraft?.view.string == "Meet at four\n\n")
        list.reply(in: root)
        let resumed = try #require(list.replyComposer?.textView)
        #expect(resumed.string == "Meet at four\n\n")
        #expect(resumed.selectedRange() == hour)
        resumed.insertText("five", replacementRange: resumed.selectedRange())
        _ = await open.scene.rest()
        #expect(resumed.string == "Meet at five\n\n")
        await open.close()
    }

    /// A tool on an inactive box uses the same click to enter the thread and perform the action.
    @Test(arguments: [false, true])
    func clickingAToolOnARestingBoxActsInThatThread(mention: Bool) async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let window = try #require(open.window.window)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        if mention {
            // This pill needs a local name check on return. The card is already showing the whole sentence.
            list.reply(in: root)
            _ = await open.scene.rest()
            let view = try #require(list.replyComposer?.textView)
            view.insertText("Ask ", replacementRange: view.selectedRange())
            view.insertPill(.user(AppScene.alice), displayText: "Alice", replacing: view.selectedRange())
            view.insertText("first?", replacementRange: view.selectedRange())
            list.letGoOfReply()
            _ = await open.scene.rest()
        }
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let box = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        let tool = mention ? box.surface.mentionButton : box.surface.formattingButton
        let tip = mention ? L10n.composerMention() : L10n.tooltipShowFormatting()
        #expect(tool.slackTooltip?.title == tip)
        let point = tool.convert(CGPoint(x: tool.bounds.midX, y: tool.bounds.midY), to: list.table)
        let original = list.replySurface.formatting.shown
        let hit = try #require(row.hitTest(point) as? NSButton)
        hit.performClick(nil)
        if mention { window.sendEvent(try ComposerFocusRealWindowTests.key("h", window)) }
        _ = await open.scene.rest()
        #expect(list.replyComposer?.window === window)
        let toolsShown = list.replySurface.formattingShown
        let inserted = list.replyComposer?.textView.string
        let editing = list.replyingIn == root
        list.replySurface.formatting.shown = original
        await open.close()
        #expect(hit === tool)
        #expect(editing)
        #expect(toolsShown == (!mention || original))
        #expect(inserted == (mention ? "Ask \u{FFFC} first? @h" : ""))
    }

    /// The reply row, including its tools, stays visible while typing or searching for an emoji.
    @Test(arguments: [false, true])
    func aFocusedCardFollowsAWindowResize(withPicker: Bool) async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let window = try #require(open.window.window)
        let root = ThreadsTabCardsCompositionTests.older
        window.setContentSize(NSSize(width: 1200, height: 900))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        list.reply(in: root)
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let composer = try #require(list.replyComposer)
        composer.textView.insertText("Review at 2", replacementRange: composer.textView.selectedRange())
        if withPicker {
            composer.openEmojiPicker(from: list.replySurface.emojiButton, preferences: list.replySurface.formatting)
            #expect(composer.emojiPicker?.isShown == true)
            // Recorded pickers have no on-screen search field to take the keyboard.
            if window.firstResponder === composer.textView { window.makeFirstResponder(nil) }
        }
        window.setContentSize(NSSize(width: 820, height: 480))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        let row = list.table.rect(ofRow: index)
        let visible = list.table.visibleRect
        let focused = withPicker ? composer.emojiPicker?.isShown == true : window.firstResponder === composer.textView
        composer.emojiPicker?.close()
        let draft = composer.textView.string
        await open.close()
        #expect(focused && draft == "Review at 2")
        #expect(row.minY >= visible.minY - 1 && row.maxY <= visible.maxY + 1, "reply \(row) in \(visible)")
    }

    /// The reader sees the new reply beside the editor without reordering the list.
    @Test(arguments: [480.0, 760.0])
    func aVisibleEditorKeepsTheNewMessageInView(height: Double) async throws {
        typealias Cards = ThreadsTabCardsCompositionTests
        let open = try await Cards.launch()
        let list = try await Cards.showThreadsTab(open)
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 950, height: height))
        window.layoutIfNeeded()

        list.reply(in: Cards.older)
        _ = await open.scene.rest()
        let latest = try EventId("$older-3:fabric.test")

        #expect(window.firstResponder === list.replyComposer?.textView)
        open.scene.transport.answer(.get, Cards.syncPath, status: 200, body: Cards.newReplySync)
        await open.scene.settle { list.rows.contains { $0.item?.id == .item(.event(latest)) } }
        let index = try #require(list.rows.firstIndex { $0.item?.id == .item(.event(latest)) })
        let reply = try #require(list.rows.firstIndex { $0.id.root == Cards.older && $0.id.place == .reply })
        let visible = list.table.visibleRect
        #expect(list.rows.first?.id.root == Cards.newer)
        #expect(visible.contains(list.table.rect(ofRow: index)))
        #expect(visible.contains(list.table.rect(ofRow: reply)))
        #expect(window.firstResponder === list.replyComposer?.textView)
        await open.close()
    }

    /// Scrolling to a previous thread is intentional. The next keystroke must bring the draft back.
    @Test func resumingAnOffscreenReplyShowsWhatWasTyped() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 820, height: 480))
        window.layoutIfNeeded()
        let root = ThreadsTabCardsCompositionTests.older
        list.reply(in: root)
        let editor = try #require(list.replyComposer?.textView)
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        list.table.scroll(.zero)
        _ = await open.scene.rest()
        let scrolledAway = !list.table.visibleRect.intersects(list.table.rect(ofRow: index))
        editor.insertText("An update", replacementRange: editor.selectedRange())
        _ = await open.scene.rest()
        let row = list.table.rect(ofRow: index)
        let visible = list.table.visibleRect
        await open.close()
        #expect(scrolledAway)
        #expect(visible.contains(row), "typing left the editor at \(row) outside \(visible)")
    }

    @Test func aReplyWithOnlyFilesKeepsItsChipsAndHeightWhileWritingInAnotherThread() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        let other = ThreadsTabCardsCompositionTests.older
        let file = ComposerAttachment.file(URL(fileURLWithPath: "/review-notes.txt"))
        list.reply(in: root)
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        list.replyComposer?.attach([file])
        _ = await open.scene.rest()
        let height = list.table.rect(ofRow: index).height

        list.reply(in: other)
        _ = await open.scene.rest()

        #expect(list.replyComposer?.attachments.isEmpty == true)
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        let box = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        #expect(box.surface.chips.map(\.content.name) == ["review-notes.txt"])
        #expect(list.table.rect(ofRow: index).height == height)
        list.reply(in: root)
        #expect(list.replyComposer?.attachments == [file])
        #expect(list.replySurface.chips.map(\.content.name) == ["review-notes.txt"])
        list.replyComposer?.removeAttachment(at: 0)
        list.reply(in: other)
        _ = await open.scene.rest()
        let updated = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        let preview = try #require(TestViews.descendants(of: updated).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        #expect(preview.surface.chips.isEmpty)
        #expect(list.table.rect(ofRow: index).height < height)
        await open.close()
    }

    /// A preview that points to a different editor must never send it.
    @Test func aRestingDraftSendsOnlyItsOwnFilesInOneClick() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        let other = ThreadsTabCardsCompositionTests.older
        var sent: [FileToSend] = []
        var places: [MessagePlacement] = []
        open.window.pane.sendFiles = { files, _, placement, _, unrecorded, finished in
            defer { finished() }
            sent += files.map(\.file)
            places.append(placement)
            files.forEach { unrecorded($0.transaction) }
        }
        let first = URL(fileURLWithPath: "/proof.pdf")
        let second = URL(fileURLWithPath: "/notes.txt")

        list.reply(in: root)
        list.replyComposer?.attach([.file(first)])
        list.reply(in: other)
        list.replyComposer?.attach([.file(second)])
        _ = await open.scene.rest()
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let box = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        let button = box.surface.sendButton
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: list.table)

        #expect(button.isTinted && row.hitTest(point) === button)
        let activate = box.surface.resumeRestingDraft
        box.surface.resumeRestingDraft = { list.replySurface }
        button.performClick(nil)
        #expect(sent.isEmpty)
        box.surface.resumeRestingDraft = activate
        button.performClick(nil)
        #expect(sent == [.file(first)])
        #expect(places == [.thread(root: root)])
        #expect(list.replyComposer?.attachments.isEmpty == true)
        list.reply(in: other)
        #expect(list.replyComposer?.attachments == [.file(second)])
        await open.close()
    }

    /// A file-only send from a card must reach the window with the card's own room and thread.
    @Test func aFileInAReplyUsesTheThreadDestination() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        list.reply(in: root)
        let composer = try #require(list.replyComposer)
        var sent: [FileToSend] = []
        var destination: RoomId?
        var relation: MessagePlacement?
        open.window.pane.sendFiles = { files, room, placement, _, unrecorded, finished in
            defer { finished() }
            sent += files.map(\.file)
            destination = room
            relation = placement
            for file in files { unrecorded(file.transaction) }
        }
        let file = URL(fileURLWithPath: "/review-notes.txt")
        let dropped = list.replySurface.dropCard?.dropSurface?.receiveDrop([.file(file)])
        composer.send()
        await open.close()
        #expect(dropped == true)
        #expect(sent == [.file(file)])
        #expect(destination == ThreadsTabCardsCompositionTests.room)
        #expect(relation == .thread(root: root))
    }

    /// Every card shows the whole message box at rest, resting for a thread reply, under one target VoiceOver reads as
    /// Reply in Thread (the box's own controls are not read); a click on the target makes that card's box the live
    /// composer, focused, with the resting box gone from the card.
    @Test func aClickOnTheBoxAtRestMakesItTheLiveComposer() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        _ = await open.scene.rest()
        let root = ThreadsTabCardsCompositionTests.older
        let index = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let box = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
        let target = try #require(TestViews.descendants(of: row).compactMap { $0 as? ThreadReplyRestButton }.first { !$0.isHidden })
        let resting = (purpose: box.surface.resting, read: box.accessibilityChildren()?.isEmpty, label: target.accessibilityLabel())

        target.performClick(nil)
        let live = list.replyingIn
        let focused = list.replyComposer.map { open.window.window?.firstResponder === $0.textView } ?? false
        let boxGone = box.isHidden && target.isHidden
        await open.close()

        #expect(resting.purpose == .threadReply)
        #expect(resting.read == true)
        #expect(resting.label == L10n.actionReplyInThread())
        #expect(live == root)
        #expect(focused)
        #expect(boxGone)
    }

    /// The inline tools toggle within the same strip on every card. Neither the resting boxes
    /// nor the live reply should change height or move when the choice changes.
    @Test func togglingInlineFormattingKeepsEveryBoxInPlace() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 1000, height: 460))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        let older = ThreadsTabCardsCompositionTests.older, newer = ThreadsTabCardsCompositionTests.newer
        let head = try #require(list.rows.firstIndex { $0.id.root == older && $0.id.place == .head })
        list.table.scroll(NSPoint(x: 0, y: list.table.rect(ofRow: head).minY))
        list.reply(in: older)
        let replyRow = { (root: EventId) in list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply } }
        let place = { () -> CGFloat? in
            replyRow(older).map { list.table.rect(ofRow: $0).minY - list.table.visibleRect.minY }
        }
        let original = list.replySurface.formatting.shown
        list.replySurface.formatting.shown = true
        list.table.layoutSubtreeIfNeeded()
        let before = (place: place(), newer: replyRow(newer).map { list.table.rect(ofRow: $0).height }, box: list.replySurface.restingGlassHeight)

        list.replySurface.formatting.shown = false
        list.table.layoutSubtreeIfNeeded()
        let after = (place: place(), newer: replyRow(newer).map { list.table.rect(ofRow: $0).height }, box: list.replySurface.restingGlassHeight)
        list.replySurface.formatting.shown = original
        await open.close()

        #expect(before.box == after.box)
        #expect(before.newer != nil && before.newer == after.newer, "newer box: \(String(describing: before.newer)) then \(String(describing: after.newer))")
        #expect(before.place != nil && before.place == after.place, "the live card's place: \(String(describing: before.place)) then \(String(describing: after.place))")
    }

    /// What a card's reply field reads, in the table's coordinates.
    struct CardReading {
        /// The field: the glass of the message box at rest, or of the live one.
        let field: CGRect
        /// The last reply's avatar.
        let avatar: CGRect
        /// The card's width (the table's).
        let width: CGFloat
        /// From the last reply's row to the field's top.
        let above: CGFloat
        /// From the field's bottom to the card's bottom edge row.
        let below: CGFloat
        /// Whether the row views from the reply row down stand where the table lays out their rows.
        let rowsInPlace: Bool
    }

    /// Reads the card of `root` now, without waiting for a frame.
    static func card(of root: EventId, in list: ThreadListViewController, live: Bool) throws -> CardReading {
        let table = list.table
        table.layoutSubtreeIfNeeded()
        let reply = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let message = try #require((0..<reply).last { list.rows[$0].item != nil && table.rect(ofRow: $0).height > 2 })
        let replyView = try #require(table.rowView(atRow: reply, makeIfNecessary: true))
        replyView.layoutSubtreeIfNeeded()
        let field: CGRect
        if live {
            list.replySurface.layoutSubtreeIfNeeded()
            field = list.replySurface.glass.convert(list.replySurface.glass.bounds, to: table)
        } else {
            let rest = try #require(TestViews.descendants(of: replyView).compactMap { $0 as? ThreadsTabRestingBox }.first { !$0.isHidden })
            rest.surface.layoutSubtreeIfNeeded()
            field = rest.surface.glass.convert(rest.surface.glass.bounds, to: table)
        }
        let messageView = try #require(table.rowView(atRow: message, makeIfNecessary: true))
        let avatarView = try #require(TestViews.descendants(of: messageView).first { String(describing: type(of: $0)) == "AvatarView" })
        let avatar = avatarView.convert(avatarView.bounds, to: table)
        let inPlace = (reply..<min(reply + 3, table.numberOfRows)).allSatisfy { index in
            table.rowView(atRow: index, makeIfNecessary: false).map { abs($0.frame.minY - table.rect(ofRow: index).minY) <= 0.5 && abs($0.frame.height - table.rect(ofRow: index).height) <= 0.5 } ?? true
        }
        return CardReading(
            field: field, avatar: avatar, width: table.bounds.width, above: field.minY - table.rect(ofRow: message).maxY,
            below: table.rect(ofRow: reply + 1).minY - field.maxY, rowsInPlace: inPlace)
    }
}
