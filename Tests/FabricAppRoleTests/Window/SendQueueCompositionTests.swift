import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import FabricWork
import Foundation
import FabricTestTime
import Testing

/// The room's outgoing queue in the production app (`instant_messaging.md` 141 to 147; `event_annotations.md`;
/// DC 12.3, 12.7; CR-W14-20): the window's account surface and `RoomActions` submit as the window does, the composed
/// owner's engine sends over the scripted wire on the scene's clock, and the store's reads (the outgoing items, the
/// timeline page the window reads) show the outcome. Weaker oracle: the wire's answers are scripted as a spec-following
/// server sends them; a server that keeps answering 502 for five minutes is not something tuwunel can be made to do.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendQueueCompositionTests {
    /// The room every test acts in.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// Alice's message the scene places in it.
    nonisolated static let received = try! EventId("$m0-0:fabric.test")
    /// The path every text send into the room starts with.
    nonisolated static let sendPrefix = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.room.message/"
    /// The path every reaction into the room starts with.
    nonisolated static let reactionPrefix = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.reaction/"
    /// The path of every `/sync` request.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"

    // MARK: Unsent messages (A86)

    @Test(arguments: ["", "One more thought."], [true, false])
    func leavingOnReturnKeepsOnlyTheNextMessage(_ followUp: String, immediately: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(Self.room)
        let composer = try #require(open.window.pane.composer)
        let caret = NSRange(location: NSNotFound, length: 0)
        open.scene.transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: #"{"event_id":"$posted:fabric.test"}"#)
        await open.scene.settled {
            composer.textView.insertText("Have we shared the index?", replacementRange: caret)
            composer.send()
            if !followUp.isEmpty { composer.textView.insertText(followUp, replacementRange: caret) }
            open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main)
            if immediately { open.session.show(Self.room, anchor: .liveEnd, thread: .main) }
        }
        await composer.sendsSettled()
        await open.commandsSettled()
        #expect(open.scene.transport.requests(.put, under: Self.sendPrefix).count == 1)
        if !immediately {
            #expect(open.window.pane.composer?.textView.string == "")
            try await open.showRoomWithRows(Self.room)
        }
        let draft = open.window.pane.composer?.textView.string
        await open.close()
        #expect(draft == followUp, "composer returned with \(String(describing: draft))")
    }

    /// Waiting on the server cannot turn a dated conversation into a brand new, undated DM.
    @Test func aPendingReplyKeepsItsDMDateAndSender() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 2) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        try await open.showRoomWithRows(Self.room)
        let surface = open.session.surface
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        let definition = RoomListDefinition(own: own)
        let parameters = RoomListParameters(filter: .people, rows: PageRows(clamping: 5), locale: Locale(identifier: "en_US_POSIX"))
        func readDM() async throws -> RoomListItem {
            let page = try await surface.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value
            return try #require(definition.build(page, parameters: parameters, prior: nil).items.first)
        }
        let original = try await readDM()
        let date = try #require(original.directMessageDate?.preview)
        let transport = open.scene.transport
        transport.hold(.put, under: Self.sendPrefix)
        let composer = try #require(open.window.pane.composer)

        composer.textView.setDocument(RichContent.document(plainBody: "On my way"))
        composer.send()
        await open.scene.settle { transport.heldKeys.contains { $0.hasPrefix("\(HTTPMethod.put) \(Self.sendPrefix)") } }
        let pending = try await readDM()
        await open.close()

        #expect(pending.directMessageDate?.preview == date)
        #expect(pending.preview == .yours(.text(UserText("On my way"))))
    }

    /// The first visible echo uses the composer formatting while the server is still holding the send.
    @Test func formattedMessageDrawsItsFirstEchoBeforeTheServerAnswers() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(Self.room)
        let timeline = open.window.timeline
        let composer = try #require(open.window.pane.composer)
        let transport = open.scene.transport
        transport.hold(.put, under: Self.sendPrefix)
        let draft = await RichContent.parseDocument(html: "<strong>bold</strong> and <code>code</code><blockquote>quoted</blockquote>")

        composer.textView.setDocument(draft)
        composer.send()
        await open.scene.settle {
            timeline.displayed.contains { if case .outgoing = $0.content { true } else { false } }
        }
        let echo = timeline.displayed.first { if case .outgoing = $0.content { true } else { false } }
        let width = try LayoutWidth(points: 480)
        let drawn = echo.flatMap { timeline.environment.textLayout.textRow(for: $0, width: width)?.document }
        let stillWaiting = { transport.heldKeys.contains { $0.hasPrefix("\(HTTPMethod.put) \(Self.sendPrefix)") } }
        await open.scene.settle { stillWaiting() }
        let heldByServer = stillWaiting()
        await open.close()

        #expect(drawn == draft)
        #expect(heldByServer)
    }

    /// Try Again on a refused message (`RoomActions.retryOutgoing`) sends it once more under the same transaction ID
    /// with the same bytes (backbone 4.5), and once the server takes it, it is delivered.
    @Test func failedMessageResentThroughRoomActionsIsDelivered() async throws {
        let open = try await Self.launch()
        let transport = open.scene.transport
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not now"}"#)
        let send = Self.message("tried again")
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        let refused = await Self.item(send.transaction, in: open) { if case .failed = $0.phase { true } else { false } }
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: #"{"event_id":"$delivered:fabric.test"}"#)

        try await open.session.actions.retryOutgoing(send.transaction, in: Self.room)
        let delivered = await Self.settledItem(send.transaction, in: open) { if case .sent = $0.phase { true } else { false } }
        let puts = transport.requests(.put, under: Self.sendPrefix)
        let paths = transport.paths(.put, prefix: Self.sendPrefix)
        await open.close()

        #expect(refused?.phase == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(delivered == .present(.sent(try EventId("$delivered:fabric.test"))))
        #expect(paths == Array(repeating: Self.sendPrefix + send.transaction.rawValue, count: 2))
        #expect(Set(puts.map(\.body)).count == 1)
    }

    /// Delete Message on a refused message (`RoomActions.discardOutgoing`) removes its echo and its row; nothing more is
    /// sent and the room's send queue is empty again.
    @Test func discardedFailedMessageLeavesNoEcho() async throws {
        let open = try await Self.launch()
        let transport = open.scene.transport
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        let send = Self.message("refused")
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        let refused = await Self.item(send.transaction, in: open) { if case .failed = $0.phase { true } else { false } }

        try await open.session.actions.discardOutgoing(send.transaction, in: Self.room)
        let echoes = await Self.firstRead(of: open) { () async -> [TransactionId]? in
            guard let items = try? await open.session.surface.echoes.echoes(in: Self.room),
                !items.contains(where: { $0.transaction == send.transaction }) || open.scene.transport.paths(.put, prefix: Self.sendPrefix).count > 1
            else {
                return nil
            }
            return items.map(\.transaction)
        }
        let queue = try await Self.sendQueue(open)
        let puts = transport.paths(.put, prefix: Self.sendPrefix)
        await open.close()

        #expect(refused?.phase == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(echoes == [])
        #expect(queue == .empty)
        #expect(puts == [Self.sendPrefix + send.transaction.rawValue])
    }

    // MARK: Reactions (A90)

    /// Reacting with "❤" and then "❤️" to one message, before either was sent, queues one annotation, whose key carries
    /// the emoji presentation selector.
    @Test func reactingTwiceWithTheSameKeySubmitsOneAnnotation() async throws {
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(systemEvents: events)
        let actions = open.session.actions

        try await actions.react(to: Self.received, in: Self.room, with: "❤")
        try await actions.react(to: Self.received, in: Self.room, with: "❤\u{FE0F}")
        let reactions = try await Self.reactions(in: open)
        await open.close()

        #expect(reactions.count == 1)
        #expect(reactions.compactMap { ReactionKey.key(ofReaction: $0.content) } == ["❤\u{FE0F}"])
    }

    /// Toggling a reaction the account already gave, synced, redacts its annotation event on the room's lane and sends
    /// no new annotation.
    @Test func togglingAConfirmedOwnReactionRedactsIt() async throws {
        let annotation = SceneMessage(
            room: Self.room, id: "$thumb-me:fabric.test", type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(Self.received.rawValue)","key":"👍️"}}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.me)
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(extra: [annotation], systemEvents: events)

        try await open.session.actions.toggleReaction(on: Self.received, in: Self.room, key: "👍")
        let queued = await Self.storedItem(where: { $0.kind == .redaction || $0.kind == .reaction }, in: open)
        let reactions = try await Self.reactions(in: open)
        await open.close()

        #expect(queued?.kind == .redaction)
        #expect(queued?.target == .event(try EventId("$thumb-me:fabric.test")))
        #expect(reactions.isEmpty)
    }

    /// Room › React with a key the account already gave (synced) sends nothing; once that reaction is being taken back
    /// (its redaction queued), reacting again queues one new annotation behind the redaction, and reacting once more
    /// sends nothing. Each reaction is read as the window reads it once `react` returned: from the inbox it was written
    /// to, or the store.
    @Test func reactingAgainWhileTheReactionIsBeingTakenBackQueuesOneNewAnnotation() async throws {
        let annotation = SceneMessage(
            room: Self.room, id: "$thumb-me:fabric.test", type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(Self.received.rawValue)","key":"👍️"}}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.me)
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(extra: [annotation], systemEvents: events)
        let actions = open.session.actions
        try await actions.react(to: Self.received, in: Self.room, with: "👍")
        let whileConfirmed = try await Self.reactions(in: open)
        try await actions.toggleReaction(on: Self.received, in: Self.room, key: "👍")
        _ = await Self.storedItem(where: { $0.kind == .redaction || $0.kind == .reaction }, in: open)

        try await actions.react(to: Self.received, in: Self.room, with: "👍")
        try await actions.react(to: Self.received, in: Self.room, with: "👍")
        let reactions = try await Self.reactions(in: open)
        let redactions = try await Self.repository(open).items(in: Self.room).filter { $0.kind == .redaction }
        await open.close()

        #expect(whileConfirmed.isEmpty)
        #expect(redactions.map(\.target) == [.event(try EventId("$thumb-me:fabric.test"))])
        #expect(reactions.compactMap { ReactionKey.key(ofReaction: $0.content) } == ["👍\u{FE0F}"])
    }

    /// Toggling a reaction still queued offline withdraws it: its row and intent go, and no redaction or send is made.
    @Test func togglingAnOutgoingOwnReactionCancelsIt() async throws {
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(systemEvents: events)
        let actions = open.session.actions
        try await actions.react(to: Self.received, in: Self.room, with: "🎉")
        let queued = await Self.storedItem(where: { $0.kind == .reaction }, in: open)

        try await actions.toggleReaction(on: Self.received, in: Self.room, key: "🎉")
        let remaining = await Self.firstRead(of: open) { () async -> [OutgoingItem]? in
            guard let items = try? await open.session.surface.echoes.echoes(in: Self.room), items.filter({ $0.kind == .reaction }).count != 1 else {
                return nil
            }
            return items
        }
        let kinds = try await open.scene.intentKinds(of: open.account.key).filter { $0 == "sync.sendRoomEvent" || $0 == "sync.redact" }
        await open.close()

        #expect(queued?.kind == .reaction)
        #expect(remaining == [])
        #expect(kinds.isEmpty)
        #expect(open.scene.transport.paths(.put, prefix: Self.reactionPrefix).isEmpty)
    }

    /// Room › React on the selected message sends an `m.reaction` whose `m.relates_to` annotates that message with the key
    /// chosen, the thumbs up carrying the emoji presentation selector; the picker offers an account without recent emoji
    /// Slack's one-click defaults, each as a reaction key carries it.
    @Test func reactSendsAnAnnotationOfTheSelectedMessageWithThePresentationSelector() async throws {
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(systemEvents: events)
        try await open.showRoomWithRows(Self.room)
        open.selectFirstMessage()
        open.scene.prompts.reaction = .chosen("👍")

        open.window.perform(.react)
        let reaction = await Self.storedItem(where: { $0.kind == .reaction }, in: open)
        let offered = open.scene.prompts.reactionChoices
        await open.close()

        let relation: JSONValue = ["rel_type": "m.annotation", "event_id": .string(Self.received.rawValue), "key": "👍\u{FE0F}"]
        #expect(reaction?.content["m.relates_to"] == relation)
        #expect(reaction?.target == .event(Self.received))
        #expect(offered == [RecentReactions.defaults.map(ReactionKey.outgoing)])
    }

    /// Room › React with "👍" and a reaction pill's toggle with "👎" send keys qualified with the emoji presentation
    /// selector, the keys their uses then count under (`RecentEmojiUse` reads the sent key), so the picker's recents offer
    /// the key that groups with the reaction; and a reaction that has not left (the Mac is offline) counts nothing yet:
    /// no `m.recent_emoji` edit waits for it.
    @Test func reactionsThroughRoomActionsSendQualifiedKeysAndCountNothingUntilTheyLeave() async throws {
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(systemEvents: events)
        let actions = open.session.actions
        let readers = open.session.surface.readers
        let echoes = open.session.surface.echoes
        let document = SharedDocumentKey.globalAccountData(try EventType("m.recent_emoji"))

        try await actions.react(to: Self.received, in: Self.room, with: "👍")
        try await actions.toggleReaction(on: Self.received, in: Self.room, key: "👎")
        let reactions = await Self.firstRead(of: open) { () async -> [OutgoingItem]? in
            guard let items = try? await echoes.echoes(in: Self.room).filter({ $0.kind == .reaction }), items.count >= 2 else {
                return nil
            }
            return items
        } ?? []
        let recorded = try await readers.read({ snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: document, in: snapshot) }).value
        await open.close()

        #expect(recorded == [])
        #expect(reactions.compactMap { ReactionKey.key(ofReaction: $0.content) } == ["👍\u{FE0F}", "👎\u{FE0F}"])
    }

    // MARK: Pending redactions (N02)

    /// Offline, an unsend of the account's newest message reads `queued` on its row; when the Mac is online again its
    /// request goes out and the row reads `sending` until sync places the redaction; the very read that shows the row
    /// redacted shows no pending redaction, and no read before it lost the redaction.
    @Test func pendingUnsendIsQueuedOfflineThenSendingAndClearsWhenItLands() async throws {
        let own = SceneMessage.ownText("$own:fabric.test", in: Self.room, body: "mine", at: 1_700_000_200_000)
        let unsend = RedactCommand(room: Self.room, target: .event(try EventId(own.id)), reason: .none, transaction: .generate())
        let redactPath = "/_matrix/client/v3/rooms/!room0:fabric.test/redact/$own:fabric.test/\(unsend.transaction.rawValue)"
        let placed =
            #"{"next_batch":"placed","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$unsent:fabric.test","type":"m.room.redaction","sender":"@me:fabric.test","origin_server_ts":1700000300000,"redacts":"$own:fabric.test","content":{"redacts":"$own:fabric.test"},"unsigned":{"transaction_id":"\#(unsend.transaction.rawValue)"}}]}}}}}"#
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(extra: [own], systemEvents: events) { transport in
            transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"quiet"}"#)
            transport.answer(.put, redactPath, status: 200, body: #"{"event_id":"$unsent:fabric.test"}"#)
        }
        _ = try await open.session.surface.commands.submit(try Command(unsend, lane: .serial(.room(Self.room)), origin: .ui))
        let queued = await Self.ownRow(in: open) { $0.pending != .none }
        events.goOnline()
        let sending = await Self.ownRow(in: open) { if case .pending(let redaction) = $0.pending { redaction.progress == .sending } else { true } }

        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: placed)
        let history = await Self.ownRows(in: open) { $0.redacted }
        let redactions = open.scene.transport.count(.put, redactPath)
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"placed"}"#)
        await open.close()

        #expect(queued?.pending == .pending(PendingRedaction(transaction: unsend.transaction, progress: .queued, purpose: .unsend, reason: .none)))
        #expect(sending?.pending == .pending(PendingRedaction(transaction: unsend.transaction, progress: .sending, purpose: .unsend, reason: .none)))
        #expect(history.last == OwnRow(redacted: true, pending: .none))
        #expect(history.dropLast().allSatisfy { !$0.redacted && $0.pending != .none })
        #expect(redactions == 1)
    }

    /// Offline, a removal of alice's message reads `queued` as a removal with its reason; cancelling it clears the row.
    @Test func cancellingAPendingRemovalClearsIt() async throws {
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(systemEvents: events)
        let removal = RedactCommand(room: Self.room, target: .event(Self.received), reason: .stated("spam"), transaction: .generate())
        _ = try await open.session.surface.commands.submit(try Command(removal, lane: .serial(.room(Self.room)), origin: .ui))
        let queued = await Self.receivedRow(in: open) { $0 != .none }

        try await open.session.actions.discardOutgoing(removal.transaction, in: Self.room)
        let cancelled = await Self.receivedRow(in: open) { $0 == .none }
        await open.close()

        #expect(queued == .pending(PendingRedaction(transaction: removal.transaction, progress: .queued, purpose: .removal, reason: .stated("spam"))))
        #expect(cancelled == PendingRedactionMark.none)
    }

    /// A removal the server refuses (`403 M_FORBIDDEN`) clears the row's pending redaction, is kept as a refusal, and the
    /// message queued after it in the room is delivered.
    @Test func refusedRedactionClearsAndTheNextMessageIsDelivered() async throws {
        let open = try await Self.launch()
        let transport = open.scene.transport
        let redactPrefix = "/_matrix/client/v3/rooms/!room0:fabric.test/redact/\(Self.received.rawValue)/"
        transport.answer(.put, pathPrefix: redactPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not allowed"}"#)
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: #"{"event_id":"$after:fabric.test"}"#)
        let removal = RedactCommand(room: Self.room, target: .event(Self.received), reason: .none, transaction: .generate())
        let after = Self.message("after the removal")

        _ = try await open.session.surface.commands.submit(try Command(removal, lane: .serial(.room(Self.room)), origin: .ui))
        _ = try await open.session.surface.sends.submit(after, origin: .ui)
        let delivered = await Self.item(after.transaction, in: open) { if case .sent = $0.phase { true } else { false } }
        let mark = await Self.receivedRow(in: open) { _ in true }
        let refusals = try await open.session.surface.readers.read { snapshot throws(StoreFailure) in
            try OutgoingRedactions.refusals(in: Self.room, account: AppScene.me, in: snapshot)
        }.value
        await open.close()

        #expect(delivered?.phase == .sent(try EventId("$after:fabric.test")))
        #expect(mark == PendingRedactionMark.none)
        #expect(refusals.map(\.failure) == [.rejected(try ErrorCode("M_FORBIDDEN"))])
        #expect(refusals.map(\.purpose) == [.removal])
    }

    // MARK: Ignored users (A64)

    /// The open threads panel lists alice's thread while the Mac is offline, so `/sync` waits for the path; once the Mac
    /// is online, the next sync delivers an `m.ignored_user_list` ignoring her (only account data changes, no event), its
    /// commit marks account data at the room (DC 9.9) and the panel's next read, the first at or after that commit, no
    /// longer lists the thread. The network change, not a backoff, decides when that sync goes out.
    @Test func ignoringTheRootSenderOnceOnlineDropsTheThreadFromTheOpenList() async throws {
        let reply = SceneMessage(
            room: Self.room, id: "$reply:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"in the thread","m.relates_to":{"rel_type":"m.thread","event_id":"\#(Self.received.rawValue)"}}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.me)
        let ignoring = #"{"next_batch":"ignored","account_data":{"events":[{"type":"m.ignored_user_list","content":{"ignored_users":{"@alice:fabric.test":{}}}}]}}"#
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await Self.launch(extra: [reply], systemEvents: events) { transport in
            transport.answer(.get, "/_matrix/client/v1/rooms/!room0:fabric.test/threads", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"No"}"#)
        }
        await open.openRoom(Self.room)
        await open.scene.settle { open.window.shownFacts?.room == Self.room }
        await open.scene.settled { open.window.perform(.threads) }
        let threads = try #require(open.window.threadsTab)
        await open.scene.settle { threads.displayed.count == 1 }
        let listed = threads.displayed.map(\.id)
        let commits = open.session.surface.feed.subscribeToEveryCommit()
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: ignoring)

        events.goOnline()
        let ignore = try #require(await Self.ignoreCommit(of: open, among: commits))
        await open.scene.settle { Self.shows(threads, readAtOrAfter: ignore) }
        let afterwards = threads.displayed.map(\.id)
        await open.close()

        #expect(listed == [Self.received])
        #expect(afterwards == [])
    }

    // MARK: Support

    /// Launches a window over one room with alice's message `received` and `extra`, the process on the clocks of `time`
    /// (the scene's own, which it moves to its next deadline whenever it rests short of a condition, unless a test passes
    /// one) with fixed backoff jitter, observing `systemEvents`, its wire answering as `script` sets it up, and returns once
    /// the process owns the account.
    static func launch(
        time: ManualTimeSource? = nil, extra: [SceneMessage] = [], systemEvents: any SystemEvents = NoSystemEvents(),
        script: (HeldTransport) -> Void = { _ in }
    ) async throws -> OpenWindow {
        let scene = try AppScene(time: time, syncJitter: .none, systemEvents: systemEvents)
        script(scene.transport)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: room, name: "Room 0", others: [], state: [])], in: account.key)
        try await scene.sync(
            [SceneMessage.text(received.rawValue, in: room, body: "message 0", at: 1_700_000_100_000)] + extra, in: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let open = OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: [room])
        await open.waitUntilOwned()
        return open
    }

    /// A text message `body` into the room, as the composer submits it.
    static func message(_ body: String) -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try! EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }

    /// The store's outgoing items of the account.
    static func repository(_ open: OpenWindow) -> OutgoingRepository {
        OutgoingRepository(readers: open.session.surface.readers, submissions: OutgoingSubmissions(), inbox: .none)
    }

    /// The room summary's send-queue state.
    static func sendQueue(_ open: OpenWindow) async throws -> SendQueueState? {
        try await open.session.surface.readers.read { snapshot throws(StoreFailure) -> SendQueueState? in
            guard case .summarised(let record) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return nil
            }
            return record.sendQueue
        }.value
    }

    /// The account's reactions among the room's outgoing items as the window reads them: the store's rows, the inbox
    /// and this process's submissions.
    static func reactions(in open: OpenWindow) async throws -> [OutgoingItem] {
        try await open.session.surface.echoes.echoes(in: room).filter { $0.kind == .reaction }
    }

    /// The first non-nil `read`, read at every event of the scene until there is one; the scene fails the wait at rest
    /// or after its last rest, and its counting wire's held requests fail as it rests.
    static func firstRead<Value: Sendable>(of open: OpenWindow, _ read: @escaping @Sendable () async -> Value?) async -> Value? {
        var found: Value?
        await open.scene.settle(untilAsync: {
            found = await read()
            return found != nil
        })
        return found
    }

    /// The outgoing item `transaction` once `accept` takes it, merged as the window reads it.
    static func item(_ transaction: TransactionId, in open: OpenWindow, where accept: @escaping @Sendable (OutgoingItem) -> Bool) async
        -> OutgoingItem?
    {
        let echoes = open.session.surface.echoes
        return await firstRead(of: open) { () async -> OutgoingItem? in
            guard let item = try? await echoes.echoes(in: room).first(where: { $0.transaction == transaction }), accept(item) else {
                return nil
            }
            return item
        }
    }

    /// The outgoing item `transaction` once `accept` takes it, or `gone` once the window no longer reads it.
    static func settledItem(_ transaction: TransactionId, in open: OpenWindow, where accept: @escaping @Sendable (OutgoingItem) -> Bool) async
        -> SettledItem?
    {
        let echoes = open.session.surface.echoes
        return await firstRead(of: open) { () async -> SettledItem? in
            guard let items = try? await echoes.echoes(in: room) else {
                return nil
            }
            guard let item = items.first(where: { $0.transaction == transaction }) else {
                return .gone
            }
            return accept(item) ? .present(item.phase) : nil
        }
    }

    /// The store's row of `transaction` once it exists.
    static func storedItem(_ transaction: TransactionId, in open: OpenWindow) async -> OutgoingItem? {
        await storedItem(where: { $0.transaction == transaction }, in: open)
    }

    /// The first of the store's outgoing items of the room that `accept` takes.
    static func storedItem(where accept: @escaping @Sendable (OutgoingItem) -> Bool, in open: OpenWindow) async -> OutgoingItem? {
        let repository = repository(open)
        return await firstRead(of: open) { () async -> OutgoingItem? in
            try? await repository.items(in: room).first(where: accept)
        }
    }

    /// The account's own message's row as the window's timeline reads it, once `accept` takes it.
    static func ownRow(in open: OpenWindow, until accept: @escaping @Sendable (OwnRow) -> Bool) async -> OwnRow? {
        await firstRead(of: open) { () async -> OwnRow? in
            guard let row = await Self.timelineRow(try? EventId("$own:fabric.test"), in: open), accept(row) else {
                return nil
            }
            return row
        }
    }

    /// Every distinct reading of the account's own message's row, at each event of the scene, until `done` takes one,
    /// which ends the list.
    static func ownRows(in open: OpenWindow, until done: @escaping @Sendable (OwnRow) -> Bool) async -> [OwnRow] {
        var history: [OwnRow] = []
        await open.scene.settle(untilAsync: {
            if let row = await timelineRow(try? EventId("$own:fabric.test"), in: open), history.last != row {
                history.append(row)
            }
            return history.last.map(done) ?? false
        })
        return history
    }

    /// The pending redaction alice's message's row carries, once `accept` takes it.
    static func receivedRow(in open: OpenWindow, until accept: @escaping @Sendable (PendingRedactionMark) -> Bool) async -> PendingRedactionMark? {
        await firstRead(of: open) { () async -> PendingRedactionMark? in
            guard let row = await Self.timelineRow(received, in: open), accept(row.pending) else {
                return nil
            }
            return row.pending
        }
    }

    /// The row of `event` in the room's live-end page, read and built by the timeline's own definition as the window's
    /// model reads it.
    static func timelineRow(_ event: EventId?, in open: OpenWindow) async -> OwnRow? {
        guard let event else {
            return nil
        }
        let definition = TimelineDefinition(own: OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key))
        let parameters = TimelineParameters(
            room: room, thread: .main, anchor: .liveEnd, rows: .page,
            formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX")))
        guard let page = try? await open.session.surface.readers.read({ snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }).value
        else {
            return nil
        }
        let items = definition.build(page, parameters: parameters, prior: nil).items
        for item in items {
            switch item.content {
            case .message(let message) where message.header.event == event: return OwnRow(redacted: false, pending: message.header.pendingRedaction)
            case .redacted(let header) where header.event == event: return OwnRow(redacted: true, pending: header.pendingRedaction)
            default: continue
            }
        }
        return nil
    }

    /// The version of the commit that stored the ignore of alice: the first of `commits`' records that marks account data
    /// at the room (DC 9.9), up to the version at which the store first reads her ignored. The scene's wait reads it now,
    /// at every commit of the window's feed and at rest (`AppScene.committed(feed:_:)`) until every commit up to that
    /// version was published, so the record is never looked for before it arrives; `nil` when no commit up to it marked
    /// the room, or when the scene came to rest before the store read her ignored, where the wait recorded its issue.
    static func ignoreCommit(
        of open: OpenWindow, among commits: ChangeSubscription, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> StoreVersion? {
        let readers = open.session.surface.readers
        var records: [CommitRecord] = []
        var stored = IgnoreStored.notYet
        let marking = await open.scene.committed(feed: open.session.surface.feed, sourceLocation: sourceLocation) { () async -> IgnoreMarking? in
            records += commits.drain()
            if case .notYet = stored, let read = try? await readers.read({ snapshot throws(StoreFailure) in try snapshot.query(ignoredUsersProbe, NoBindings()).first }),
                (read.value ?? 0) > 0
            {
                stored = .at(read.version)
            }
            guard case .at(let version) = stored, records.contains(where: { $0.commitSeq >= version.commitSeq }) else {
                return nil
            }
            guard let record = records.first(where: { $0.commitSeq <= version.commitSeq && $0.changes.touches([.accountData], in: room) }) else {
                return .unmarked
            }
            return .marked(StoreVersion(generation: record.generation, commitSeq: record.commitSeq))
        }
        guard case .marked(let version) = marking else {
            return nil
        }
        return version
    }

    /// Whether `threads` shows its model's threads as read at `version` or later.
    static func shows(_ threads: ThreadListViewController, readAtOrAfter version: StoreVersion) -> Bool {
        guard let model = threads.model, let shown = model.shownVersion, shown >= version else {
            return false
        }
        switch model.content {
        case .loaded(let output): return threads.displayed == output.items
        case .failedKeeping, .loading, .failed: return false
        }
    }
}

/// Whether the store reads the ignore yet.
enum IgnoreStored {
    /// Not yet.
    case notYet
    /// First at this version.
    case at(StoreVersion)
}

/// What the commits up to the version that first stored the ignore show, once all of them were published.
enum IgnoreMarking: Sendable {
    /// The commit at this version marked account data at the room.
    case marked(StoreVersion)
    /// None of them marked the room.
    case unmarked
}

/// A message row as the pending-redaction tests compare it.
struct OwnRow: Sendable, Equatable {
    let redacted: Bool
    /// The redaction on its way, if any.
    let pending: PendingRedactionMark
}

/// Where an outgoing item ended up.
enum SettledItem: Sendable, Equatable {
    /// It is still read, in this phase.
    case present(OutgoingPhase)
    /// It is no longer read.
    case gone
}

/// How many users the account ignores (`ignored_user`).
private let ignoredUsersProbe: some StoreQuery<NoBindings, Int64> = SyncModule.query("SELECT COUNT(*) FROM ignored_user")
