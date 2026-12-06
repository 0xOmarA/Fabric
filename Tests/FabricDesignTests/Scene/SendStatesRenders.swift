import AppKit
import FabricComponents
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import FabricWork
import Foundation
import Testing

/// The send states and the More actions menu's last section (owner 2026-11-08) rendered over the design corpus through
/// `DesignScene`, light and dark: Design Review with Noor's last messages sent (read by four people), failed and still
/// sending, nothing under the sent one as in Slack; the same three in the thread card; and the More actions menu opened
/// on Noor's sent message and on another person's message with the Seen by list open, drawn over the window where the
/// hover bar's More opens it (an open menu is the system's window and cannot be rendered offscreen, DESIGN.md 5.4: the
/// menus are drawn from their items by `MenuPicture`, and recorded in the renders' sidecars).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendStatesRenders {
    /// Noor's message the others read.
    /// The later own message nobody has read (C-120's zero-receipt end state).
    static let unseenText = "One more note before I go"
    static let sentText = "Pushed the new sidebar spacing, have a look when you can"
    /// Noor's message the server refuses.
    static let failedText = "Notes from the review are in the doc"
    /// Noor's message still on its way.
    static let sendingText = "One more thing about the header"
    /// The people who read Noor's sent message, in the order they read it.
    static let readers: [CorpusPerson] = [.ava, .ben, .maya, .chloe]

    /// The conversation and the thread card each show Noor's sent, failed and sending messages: the rows draw "Not
    /// delivered" with Try Again and Delete under the failed one and no "Delivered", "Read by" or "Sending…" anywhere;
    /// Noor's menu ends with "Delivered" and "Seen by 4", whose list names the four readers newest first, and another
    /// person's ends with "Seen by" alone; every render and composite is written in light and dark. The corpus's own
    /// failed send is deleted first, so the conversation shows only this run's three; the menus are opened from the hover
    /// bar's row after the thread card closes, the hover bar's ⋮ opening each as Slack's card drawn in the window (C65).
    /// Slack's emoji picker from the hover bar's Add Reaction (C50) and Slack's "Delete message" modal for Noor's message
    /// (C68) are rendered as the app shows them, each drawn in the window: the picker's Frequently Used is what the app
    /// offered from the hover bar's Add Reaction (the scene's prompts record the app's offer, and the picker shows it as
    /// the app's prompts do), the account's stored recent emoji then Slack's defaults, and starts with the bar's three
    /// emoji; the modal's Cancel and Delete are Lato Bold 15 and no run of the modal is in another face;
    /// GlassAudit reports nothing of the hover bar's glass under either menu.
    /// The failure line carries the server's refusal after its separator in one run (C-401).
    @Test func sendStatesRenderTheConversationTheThreadAndTheMenus() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "send-states")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let room = try #require(manifest.rooms[.designReview])
            let root = try #require(ActionsRenders.threadRoot(in: manifest))
            await scene.show(room, at: .liveEnd, in: session)
            let window = try #require(scene.composition.window)
            let sends = SceneSends(scene: scene, session: session, room: room)
            var outputs: [RenderOutput] = []
            var lines: [[String]] = []
            try await sends.showLatest(in: window.timeline)
            try await sends.deleteFailed(in: window.timeline)

            let sent = try await sends.sendAndPlace(Self.sentText, thread: .main, shownIn: window.timeline)
            for person in Self.readers {
                await scene.advance(by: .seconds(20))
                try await corpus.receipt(of: person, reading: sent, in: room)
            }
            let model = try #require(window.timeline.model)
            try await scene.settle("four people's receipts of Noor's message") { () async -> Bool in
                if case .readers(let readers) = await model.readers(of: sent) { readers.count == Self.readers.count } else { false }
            }
            try await sends.showLatest(in: window.timeline)
            try await sends.sendRefused(Self.failedText, thread: .main, shownIn: window.timeline)
            let releaseMain = try await sends.sendPending(Self.sendingText, thread: .main, shownIn: window.timeline)
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "send-states", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                lines.append(RenderedTranscript.rowLines(in: try #require(scene.window)))
            }
            try await releaseMain()

            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") {
                window.openThread(root, in: timelineKey)
            }
            try await scene.settle("the thread card's root and replies") {
                TimelineItem.contains(row: .item(.event(root)), in: window.threadCard.timeline.displayed) && window.threadCard.timeline.displayed.count >= 5
            }
            _ = try await sends.sendAndPlace("Spacing is in, thread version", thread: .thread(root: root), shownIn: window.threadCard.timeline)
            try await sends.sendRefused("Attaching the before and after", thread: .thread(root: root), shownIn: window.threadCard.timeline)
            let releaseThread = try await sends.sendPending("Last tweak coming", thread: .thread(root: root), shownIn: window.threadCard.timeline)
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s9", state: "send-states-thread", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                lines.append(RenderedTranscript.rowLines(in: try #require(scene.window)))
            }
            try await releaseThread()
            await scene.operate("scene.closeThread") {
                window.closeThread()
            }

            let unseen = try await sends.sendAndPlace(Self.unseenText, thread: .main, shownIn: window.timeline)
            let other = try #require(Self.otherMessage(before: sent, in: window.timeline))
            var menus: [MenuRun] = []
            var menuUsedUp = false
            for (event, state) in [(sent, "menu-own"), (other, "menu-others"), (unseen, "menu-own-unseen")] {
                await scene.operate("scene.hover") {
                    ActionsRenders.row(of: event, in: window.timeline)?.setHovering(true)
                }
                try await scene.settle("the hover bar over the message") { !window.timeline.hoverBar.isHidden }
                await scene.operate("scene.openMessageMenu") {
                    if let more = window.timeline.hoverBar.cellButtons.last {
                        window.timeline.hoverCellChosen(.more, anchor: more)
                    }
                }
                let card = try #require(MenuCard.showing(in: scene.window))
                let menu = card.view.cardMenu
                try await scene.settle("the Seen by row's readers") {
                    menu.items.contains { $0.title.hasPrefix(L10n.actionsMenuSeenBy(count: 0).dropLast()) || $0.title == L10n.actionsMenuNotSeenYet() }
                }
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s8", state: state, appearance: appearance)
                    let output = try await scene.render(RenderRequest(key: key, menus: [menu]), into: folder)
                    outputs.append(output)
                }
                if event == sent {
                    let host = try #require(scene.window)
                    let composer = try #require(window.pane.composer?.textView)
                    let focused = host.makeFirstResponder(composer)
                    let up = try #require(NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                        windowNumber: host.windowNumber, context: nil, characters: "\u{F700}",
                        charactersIgnoringModifiers: "\u{F700}", isARepeat: false, keyCode: 126))
                    card.view.highlight(nil, opening: false)
                    let forwarded = MenuCard.routeLocalEvent(up, to: card)
                    if let forwarded { composer.keyDown(with: forwarded) }
                    menuUsedUp = focused && forwarded == nil && card.view.highlighted != nil && window.timeline.inlineEditor == nil
                    for appearance in RenderSet.a.appearances {
                        try await ShellRenders.appear(appearance, in: scene)
                        let key = try RenderKey(surface: "s8", state: "menu-own-keyboard", appearance: appearance)
                        outputs.append(try await scene.render(RenderRequest(key: key, menus: [menu]), into: folder))
                    }
                }
                menus.append(MenuRun(menu: menu))
                await scene.operate("scene.closeMessageMenu") {
                    card.close(.cancelled)
                    ActionsRenders.row(of: event, in: window.timeline)?.setHovering(false)
                }
            }
            await scene.operate("scene.hover") {
                ActionsRenders.row(of: sent, in: window.timeline)?.setHovering(true)
            }
            try await scene.settle("the hover bar over the message") { !window.timeline.hoverBar.isHidden }
            let barEmoji = window.timeline.hoverBar.cells.compactMap { cell -> String? in if case .emoji(let key) = cell { key } else { nil } }
            let stored = try await session.surface.readers.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot).recent }.value
            let asked = scene.prompts.reactionChoices.count
            await scene.operate("scene.addReaction") {
                if let add = window.timeline.hoverBar.cellButtons.first(where: { $0.accessibilityLabel() == L10n.actionsAddReaction() }) {
                    window.timeline.hoverCellChosen(.addReaction, anchor: add)
                }
            }
            try await scene.settle("the reactions the app offered") { scene.prompts.reactionChoices.count > asked }
            let offered = try #require(scene.prompts.reactionChoices.last)
            let shownPicker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen, frequentlyUsed: offered)
            await scene.operate("scene.openEmojiPicker") {
                if let add = window.timeline.hoverBar.cellButtons.first(where: { $0.accessibilityLabel() == L10n.actionsAddReaction() }) {
                    shownPicker.show(from: add, placement: .reaction(rect: nil))
                }
            }
            let picker = try #require(EmojiPickerController.showing(in: scene.window))
            let layout = picker.pickerView.grid.layout
            let recentEnd = layout.headings.dropFirst().first?.frame.minY ?? .infinity
            let frequentlyUsed = layout.items.filter { $0.frame.minY < recentEnd }.map(\.entry.emoji)
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "emoji-picker", appearance: appearance)), into: folder))
            }
            await scene.operate("scene.closeEmojiPicker") {
                picker.close()
                ActionsRenders.row(of: sent, in: window.timeline)?.setHovering(false)
            }
            let shownWindow = try #require(scene.window)
            await scene.operate("scene.openDeleteModal") {
                DeleteMessageModal.show(
                    MessagePreview(sender: CorpusPerson.noor.displayName, senderID: CorpusPerson.noor.userID, time: "10:00 AM", text: Self.sentText), in: shownWindow
                ) { _ in }
            }
            let modal = try #require(DeleteMessageModal.showing(in: scene.window))
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "delete-modal", appearance: appearance)), into: folder))
            }
            await scene.operate("scene.closeDeleteModal") {
                modal.close(confirmed: false)
            }
            _ = try DesignAudits.write(outputs, surface: "s8-send-states", context: .other, into: folder)
            return SendStatesRun(
                outputs: outputs, lines: lines, menus: menus, menuUsedUp: menuUsedUp,
                reactions: OfferedReactions(stored: stored, bar: barEmoji, offered: offered, frequentlyUsed: frequentlyUsed))
        }

        // Assert
        #expect(run.value.outputs.count == 8 * RenderSet.a.appearances.count)
        let unseenMenu = run.value.menus.count > 2 ? run.value.menus[2].lastSection : []
        #expect(unseenMenu.last?.title == L10n.actionsMenuNotSeenYet(), "\(unseenMenu.map(\.title))")
        #expect(run.value.menuUsedUp)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        let reactions = run.value.reactions
        #expect(reactions.offered == RecentReactions.list(of: reactions.stored), "\(reactions)")
        #expect(reactions.frequentlyUsed == reactions.offered, "\(reactions)")
        #expect(reactions.bar.count == 3 && Array(reactions.offered.prefix(3)) == reactions.bar, "\(reactions)")
        for output in run.value.outputs where ["menu-own", "menu-others", "menu-own-keyboard"].contains(output.sidecar.render.state) {
            #expect(MessageActionsSidecar.hoverGlass(in: output.sidecar).count == 1, "\(output.sidecar.render)")
            #expect(MessageActionsSidecar.hoverGlassFindings(in: output.sidecar).isEmpty, "\(MessageActionsSidecar.hoverGlassFindings(in: output.sidecar))")
        }
        let modals = run.value.outputs.filter { $0.sidecar.render.state == "delete-modal" }
        #expect(modals.count == RenderSet.a.appearances.count)
        for output in modals {
            let views = MessageActionsSidecar.deleteModal(in: output.sidecar)
            let runs = views.flatMap(\.textRuns)
            let buttons = views.filter { $0.className.hasSuffix(".SlackModalButton") && $0.visibility == .shown }.flatMap(\.textRuns)
            #expect(buttons.map(\.text).sorted() == [L10n.deleteModalCancel(), L10n.deleteModalConfirm()].sorted(), "\(runs.map(\.text))")
            #expect(buttons.allSatisfy { $0.font == "Lato-Bold" && $0.size == 15 }, "\(buttons.map { ($0.text, $0.font, $0.size) })")
            let ids = Set(views.map(\.id))
            let faces = FontAudit.findings(in: output.sidecar).filter { $0.view.map(ids.contains) == true }
            #expect(faces.isEmpty, "\(faces)")
        }
        for lines in run.value.lines {
            let shown = lines.map(Self.withoutIsolates)
            let failure = shown.first { $0.hasPrefix(L10n.timelineNotDelivered()) }
            #expect(failure?.contains(" · ") == true, "\(shown)")
            #expect(!shown.contains { $0.hasPrefix("Delivered") || $0.hasPrefix("Read ") || $0 == L10n.timelineSending() }, "\(shown)")
        }
        let own = run.value.menus.first?.lastSection ?? []
        let others = run.value.menus.count > 1 ? run.value.menus[1].lastSection : []
        let ownTitles = own.map { Self.withoutIsolates($0.title) }
        let otherTitles = others.map(\NSMenuItem.title)
        #expect(ownTitles.first?.hasPrefix("Delivered ") == true, "\(ownTitles)")
        #expect(own.last?.title == L10n.actionsMenuSeenBy(count: Self.readers.count))
        #expect(own.last?.submenu?.items.count == Self.readers.count)
        #expect(own.last?.submenu?.items.first?.title.hasPrefix(CorpusPerson.chloe.displayName) == true)
        #expect(otherTitles.count == 1 && otherTitles.first?.hasPrefix(String(L10n.actionsMenuSeenBy(count: 0).dropLast())) == true, "\(otherTitles)")
    }

    /// The newest message of another person before `event` in `timeline`.
    static func otherMessage(before event: EventId, in timeline: TimelineViewController) -> EventId? {
        guard let index = TimelineItem.index(ofRow: .item(.event(event)), in: timeline.displayed) else {
            return nil
        }
        for item in timeline.displayed[..<index].reversed() {
            if case .message(let message) = item.content, message.header.authorship == .others {
                return message.header.event
            }
        }
        return nil
    }

    /// Writes `menu`, with its Seen by list open beside it, over `output`'s render where the hover bar's More opens it:
    /// the menu's top-right under the bar's trailing end, the list to the menu's left level with the Seen by row (the
    /// menu sits near the window's trailing edge, as Slack's opens leftward, `message-actions/015`, `019`).
    static func compose(_ menu: NSMenu, over output: RenderOutput, hoverBar: NSView, appearance: FabricTestHarness.DesignAppearance) throws {
        guard let window = ViewTreeIsland.window(of: hoverBar) else {
            return
        }
        let bar = hoverBar.convert(hoverBar.bounds, to: nil)
        let height = window.frame.height
        let seenIndex = menu.items.lastIndex { $0.submenu != nil }
        let picture = MenuPicture(menu: menu, highlighted: seenIndex)
        // Under the bar where it fits; otherwise moved up until its bottom is 8 pt inside the window, as macOS moves a menu
        // that would leave the screen.
        let origin = NSPoint(x: bar.maxX - picture.bounds.width, y: min(height - bar.minY + 4, height - picture.bounds.height - 8))
        var pictures: [(MenuPicture, NSPoint)] = [(picture, origin)]
        if let seenIndex, let list = menu.items[seenIndex].submenu, let row = picture.frame(ofItemAt: seenIndex) {
            let listPicture = MenuPicture(menu: list)
            let top = min(origin.y + row.minY - MenuPicture.padding, height - listPicture.bounds.height - 8)
            pictures.append((listPicture, NSPoint(x: origin.x - listPicture.bounds.width + 2, y: top)))
        }
        let name = output.png.deletingPathExtension().lastPathComponent + "-menu-open.png"
        guard let drawing = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua) else {
            return
        }
        try MenuComposite.write(
            over: output.png, scale: CGFloat(output.sidecar.scale), pictures: pictures, appearance: drawing,
            to: output.png.deletingLastPathComponent().appending(path: name))
    }

    /// `text` without the bidirectional isolates the strings put around names and times.
    static func withoutIsolates(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }
}

/// Noor's sends in one room of a scene, each driven to the state a render needs.
@MainActor
struct SceneSends {
    /// The scene.
    let scene: DesignScene
    /// Noor's session.
    let session: AccountSession
    /// The room.
    let room: RoomId

    /// Sends `text` into `thread` and returns its event once `timeline` shows it placed.
    func sendAndPlace(_ text: String, thread: SendThread, shownIn timeline: TimelineViewController) async throws -> EventId {
        let world = scene.worlds.org.model
        let noor = CorpusPerson.noor.userID
        let room = room
        let before = Set(world.timeline(of: room).filter { $0.sender == noor }.map(\.eventId))
        try await submit(text, thread: thread)
        var placed: EventId?
        try await scene.settle("Noor's message on the world and placed in the window") {
            guard let id = world.timeline(of: room).last(where: { $0.sender == noor && !before.contains($0.eventId) })?.eventId,
                let event = try? EventId(id)
            else {
                return false
            }
            placed = event
            return Self.ownEvents(in: timeline).contains(event)
        }
        guard let placed else {
            throw CorpusFailure.fabric("Noor's message was not placed")
        }
        return placed
    }

    /// Shows the newest rows of `timeline` (Jump to Latest) and waits until its window reaches the live end, where the
    /// account's messages on their way show.
    func showLatest(in timeline: TimelineViewController) async throws {
        await scene.operate("scene.latest") {
            timeline.jumpToLatestRows(nil)
        }
        try await scene.settle("the conversation at its live end") { timeline.model?.reachesLiveEnd == true }
    }

    /// Deletes the failed messages `timeline` shows, as their Delete does, and waits until they are gone.
    func deleteFailed(in timeline: TimelineViewController) async throws {
        let failed = timeline.displayed.filter { item in
            if case .outgoing(let echo) = item.content, case .failed = echo.phase { true } else { false }
        }
        await scene.operate("scene.deleteFailed") {
            for item in failed {
                timeline.perform(.deleteUnsent, on: item)
            }
        }
        try await scene.settle("the failed messages deleted") {
            !timeline.displayed.contains { item in failed.contains { $0.id == item.id } }
        }
    }

    /// Sends `text` into `thread` with the server refusing it (`403 M_FORBIDDEN`) and returns once `timeline` shows it
    /// failed.
    func sendRefused(_ text: String, thread: SendThread, shownIn timeline: TimelineViewController) async throws {
        let server = scene.worlds.org.server
        let prefixes = DesignCorpus.sendPrefixes(of: room).filter { !server.exchanges(matching: RequestPattern(.put, pathPrefix: $0)).isEmpty }
        guard let prefix = prefixes.first else {
            throw CorpusFailure.fabric("no send of the room reached the world yet")
        }
        server.enqueue(.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "You are not allowed to send here")), for: RequestPattern(.put, pathPrefix: prefix))
        let transaction = try await submit(text, thread: thread)
        try await scene.settle("Noor's refused message failed") {
            timeline.displayed.contains { item in
                if case .outgoing(let echo) = item.content, echo.transaction == transaction, case .failed = echo.phase { true } else { false }
            }
        }
    }

    /// Sends `text` into `thread` while the world holds the room's sends, moves the clock past the pending look's 2 s,
    /// and returns what lets it go on: the holds end, the failed messages of `timeline` are deleted as their Delete does
    /// (a failed message keeps the room's queue until it is retried or deleted), and it waits until no message is on its
    /// way.
    func sendPending(_ text: String, thread: SendThread, shownIn timeline: TimelineViewController) async throws -> () async throws -> Void {
        let server = scene.worlds.org.server
        let held = DesignCorpus.sendPrefixes(of: room).map { RequestPattern(.put, pathPrefix: $0) }
        for match in held {
            server.hold(match)
        }
        let transaction = try await submit(text, thread: thread)
        try await scene.settle("Noor's message on its way") {
            timeline.displayed.contains { item in
                if case .outgoing(let echo) = item.content { echo.transaction == transaction } else { false }
            }
        }
        await scene.advance(by: DesignCorpus.pendingLook)
        try await scene.settle("Noor's message in its pending look") {
            timeline.displayed.contains { item in
                if case .outgoing(let echo) = item.content { echo.transaction == transaction && echo.pendingLook == .shown } else { false }
            }
        }
        return {
            for match in held {
                server.release(match)
            }
            try await deleteFailed(in: timeline)
            try await scene.settle("Noor's messages placed") {
                !timeline.displayed.contains { if case .outgoing = $0.content { true } else { false } }
            }
        }
    }

    /// Submits `text` into `thread` as the composer's send does: a thread reply carries its `m.thread` relation with the
    /// reply fallback to the root.
    @discardableResult
    private func submit(_ text: String, thread: SendThread) async throws -> TransactionId {
        var content: JSONObject = ["msgtype": "m.text", "body": .string(text)]
        if case .thread(let root) = thread {
            content = [
                "msgtype": "m.text", "body": .string(text),
                "m.relates_to": .object([
                    "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": .bool(true),
                    "m.in_reply_to": .object(["event_id": .string(root.rawValue)]),
                ]),
            ]
        }
        let transaction = TransactionId.generate()
        let send = SendRoomEventCommand(
            room: room, transaction: transaction, eventType: try EventType("m.room.message"), content: content, kind: .message, target: .none, thread: thread)
        _ = try await session.surface.sends.submit(send, origin: .ui)
        return transaction
    }

    /// The account's placed messages `timeline` shows, newest last.
    static func ownEvents(in timeline: TimelineViewController) -> [EventId] {
        timeline.displayed.compactMap { item in
            guard case .message(let message) = item.content, message.header.authorship == .own else {
                return nil
            }
            return message.header.event
        }
    }
}

/// One opened menu of the run.
struct MenuRun {
    /// The menu.
    let menu: NSMenu

    /// Its items after its last separator.
    @MainActor
    var lastSection: [NSMenuItem] {
        guard let separator = menu.items.lastIndex(where: \.isSeparatorItem) else {
            return []
        }
        return Array(menu.items[(separator + 1)...])
    }
}

/// What the send states run produced.
struct SendStatesRun {
    /// The window renders.
    let outputs: [RenderOutput]
    /// The rows' drawn lines of each conversation and thread render.
    let lines: [[String]]
    /// The menus opened, Noor's message's then another person's.
    let menus: [MenuRun]
    /// The owning menu highlighted a row without opening the inline editor.
    let menuUsedUp: Bool
    /// The reactions the hover bar and the picker offered.
    let reactions: OfferedReactions
}

/// The reactions a scene's hover bar and emoji picker offered (DESIGN.md C50, C51).
struct OfferedReactions: CustomStringConvertible {
    /// The account's `m.recent_emoji` as the store held it, most recent first.
    let stored: [String]
    /// The hover bar's emoji, leading to trailing.
    let bar: [String]
    /// What the app offered the picker from the bar's Add Reaction.
    let offered: [String]
    /// The picker's Frequently Used section.
    let frequentlyUsed: [String]

    /// The four lists, for a failure's message.
    var description: String {
        "stored \(stored), bar \(bar), offered \(offered), frequently used \(frequentlyUsed)"
    }
}
