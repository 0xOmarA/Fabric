import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// DESIGN.md 3.32.6's announcements over the production composition, recorded by the scene's accessibility recorder
/// on the scene's clock: each event announces once at its table's priority and within its cap, and the scope, view and
/// filter changes of 3.5.10 are each announced once by their words.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AnnouncementsCompositionTests {
    /// The space the scope tests choose.
    nonisolated static let spaceName = "Climbing Club"

    /// With VoiceOver running and the composer focused: a flood of 100 messages from Alice through the account's own
    /// sync (five a second for 20 s, each batch a `/sync` answer of the scene's homeserver), two people starting to type a
    /// second apart, a change of the list's view and a health problem. New messages are announced at medium priority at
    /// most once every 5 s and every message is counted in exactly one announcement; typing at low priority once, then
    /// once 5 s later; the view at medium priority once; the health problem at high priority once; nothing else is said.
    @Test func announcementsStayWithinTheirCaps() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let room = "!flood:fabric.test"
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s0", room: room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s0") }
        let window = try #require(composition.window)
        let session = try #require(window.session)
        let roomId = try RoomId(room)
        await scene.settled { session.open(roomId, origin: .keyboard) }
        await scene.settle { !window.timeline.displayed.isEmpty && window.pane.composer != nil }
        let composer = try #require(window.pane.composer?.textView)
        window.window?.makeFirstResponder(composer)
        window.publisher.windowChanged(.keyAndVisible)
        scene.screenReader.state = .running
        let start = try #require(scene.announcements.clock?.now())
        let typing = window.typingAnnouncer
        let ava = L10n.typingOne(person: UserText("Ava"))
        let both = L10n.typingTwo(first: UserText("Ava"), second: UserText("Ben"))
        let board = try #require(composition.process?.environment.board)

        // Act
        typing.typingChanged(ava, from: window.pane.composerSurface)
        var batches: [String] = []
        for batch in 0..<20 {
            let bodies = (0..<5).map { "flood \(batch) \($0)" }
            #expect(scene.answerSync(from: "s\(batch)", with: try AppScene.syncResponse(next: "s\(batch + 1)", room: room, messages: bodies, joining: false)))
            let last = try EventId("$flood-\(batch)-4")
            await scene.settle { scene.syncParked(from: "s\(batch + 1)") && window.timeline.displayed.contains { $0.id == .item(.event(last)) } }
            let rows = window.timeline.displayed
            let events = rows.compactMap(\.shownEvent).map(\.rawValue)
            let followingMarker = rows.firstIndex { $0.id == .readMarker }.flatMap { marker in
                rows.dropFirst(marker + 1).first?.shownEvent?.rawValue
            }
            batches.append(
                "s\(batch + 1) tail \(events.suffix(6)), marker before \(followingMarker ?? "none"), live \(window.timeline.model?.reachesLiveEnd == true), groups \(window.timeline.environment.announcer.announcedCounts)")
            if batch == 1 {
                typing.typingChanged(both, from: window.pane.composerSurface)
            }
            await scene.time.advance(by: .seconds(1))
        }
        await scene.time.advance(by: .seconds(5))
        await window.timeline.environment.announcer.settled()
        await typing.settled()
        await scene.settled { session.chooseView(.directMessages) }
        await board.report(.problem(.sessionEnded), from: .session, account: account.key)
        await scene.settle { session.health.lastRead == .degraded(.sessionEnded) }
        await scene.time.advance(by: DeliveryNoticeHold.settle)
        await scene.settle { session.health.selection == .banner(.delivery(.sessionEnded)) }
        let requests = scene.announcements.requests
        let counts = window.timeline.environment.announcer.announcedCounts
        _ = await scene.quit(composition, run: run)

        // Assert
        let kinds = AnnouncementCaps.Kinds(typing: [ava, both], scope: [L10n.railDirectMessages()])
        let problems = AnnouncementCaps.problems(in: requests, kinds: kinds)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
        #expect(counts.reduce(0, +) == 100, "\(counts); \(batches.joined(separator: "\n"))")
        #expect(counts.count <= 5, "\(counts)")
        let typed = requests.filter { kinds.kind(of: $0) == .typing }
        #expect(typed.map(\.text) == [ava, both], "\(typed)")
        #expect(typed.compactMap { $0.at.map { $0 - start } } == [.zero, .seconds(5)], "\(typed)")
        #expect(requests.count { kinds.kind(of: $0) == .scope } == 1, "\(requests)")
        #expect(requests.count { kinds.kind(of: $0) == .health } == 1, "\(requests)")
    }

    /// A read finished before Jump to First Unread can clear the old New line before its replacement draws.
    /// VoiceOver counts the whole arrival once, even when the server repeats those events. The window is covered only once
    /// every read the opening started has ended, so the hand-driven frame starts the read of the sync that cleared the
    /// line however long the opening's own reads take (a read of the window waits for the one still running).
    @Test func aReceiptMovingTheNewLineDoesNotHideNewMessagesFromVoiceOver() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let room = "!receipts:example.org"
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        let seed = try EventId("$seed")
        #expect(scene.answerSync(
            from: nil, with: try AppScene.syncResponse(next: "start", room: room, messages: ["seed", "opening"], joining: true, receipt: seed)))
        await scene.settle { scene.syncParked(from: "start") }
        let window = try #require(composition.window)
        let session = try #require(window.session)
        let roomId = try RoomId(room)
        await scene.settled { session.open(roomId, origin: .keyboard) }
        await scene.settle { window.timeline.displayed.contains { $0.id == .readMarker } }
        let model = try #require(window.timeline.model)
        await scene.settle { Self.readsEnded(of: model) }
        let source = try #require(scene.frames.sources.last)
        #expect(model.anchor == .liveEnd)
        let before = window.timeline.displayed.map(\.id)
        window.publisher.windowChanged(.keyAndVisible)
        scene.screenReader.state = .running
        let read = try EventId("$two")
        let unread = try EventId("$three")
        let opening = try EventId("$opening")
        let words = ["one", "two", "three"]

        // Act
        // Stopping frames alone leaves the window reading and holds its New line in place.
        window.publisher.windowChanged(.notAttended)
        scene.frames.covered = true
        #expect(scene.answerSync(
            from: "start", with: try AppScene.syncResponse(next: "cleared", room: room, messages: [], joining: false, receipt: opening)))
        await scene.settle { scene.syncParked(from: "cleared") }
        let earlierReadCount = model.statistics.readsStarted
        await scene.settled { source.refresh() }
        #expect(model.statistics.readsStarted > earlierReadCount, "the sync without unread messages started a window read")
        await model.untilQueryRunning(atMost: 1)
        model.showFirstUnread()
        #expect(scene.answerSync(
            from: "cleared", with: try AppScene.syncResponse(next: "moved", room: room, messages: words, joining: false, receipt: read)))
        await scene.settle { scene.syncParked(from: "moved") }
        let whileCovered = window.timeline.displayed.map(\.id)
        scene.frames.covered = false
        window.publisher.windowChanged(.keyAndVisible)
        await scene.settle {
            scene.syncParked(from: "moved") && window.timeline.displayed.contains { $0.shownEvent == unread }
        }
        let after = window.timeline.displayed.map(\.id)
        #expect(scene.answerSync(
            from: "moved", with: try AppScene.syncResponse(next: "repeated", room: room, messages: words, joining: false, receipt: read)))
        await scene.settle { scene.syncParked(from: "repeated") }
        await scene.time.advance(by: NewMessageAnnouncer.interval)
        await window.timeline.environment.announcer.settled()
        let counts = window.timeline.environment.announcer.announcedCounts
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(before.contains(.readMarker))
        #expect(whileCovered == before)
        let beforeLine = try #require(after.firstIndex(of: .item(.event(read))))
        let line = try #require(after.firstIndex(of: .readMarker))
        let afterLine = try #require(after.firstIndex(of: .item(.event(unread))))
        #expect(beforeLine < line && line < afterLine, "the New line moved past both of the first two new messages")
        #expect(counts == [3], "the original sync and its replay read \(counts)")
    }

    /// Whether every read of `model`'s window has ended and was applied or discarded at a frame: none is still running
    /// or waiting for its frame, so the next read starts at the next frame.
    static func readsEnded(of model: TimelineModel) -> Bool {
        let statistics = model.statistics
        return statistics.readsStarted == statistics.applications + statistics.discardedResults
    }

    /// The caps check fails on each planted mistake: new messages announced 1 s apart, typing at medium priority, a
    /// health problem announced twice, the same scope said twice, and words no event of the table gives.
    @Test func capsCheckFailsOnPlantedMistakes() {
        // Arrange
        let zero = TimeSourceInstantClock(ManualTimeSource().timeSource).now()
        let kinds = AnnouncementCaps.Kinds(typing: ["Ava is typing…"], scope: [Self.spaceName])
        let planted = [
            RecordedAnnouncement(text: "New message from Alice", priority: .medium, at: zero),
            RecordedAnnouncement(text: "5 new messages from Alice", priority: .medium, at: zero + .seconds(1)),
            RecordedAnnouncement(text: "Ava is typing…", priority: .medium, at: zero),
            RecordedAnnouncement(text: "Session ended", priority: .high, at: zero),
            RecordedAnnouncement(text: "Session ended", priority: .high, at: zero + .seconds(6)),
            RecordedAnnouncement(text: Self.spaceName, priority: .medium, at: zero),
            RecordedAnnouncement(text: Self.spaceName, priority: .medium, at: zero + .seconds(7)),
            RecordedAnnouncement(text: "Message sent", priority: .low, at: zero),
        ]

        // Act
        let problems = AnnouncementCaps.problems(in: planted, kinds: kinds)

        // Assert
        #expect(problems.contains { $0.hasPrefix("new messages 1.0 s apart") }, "\(problems)")
        #expect(problems.contains { $0.hasPrefix("typing at medium") }, "\(problems)")
        #expect(problems.contains { $0.hasPrefix("health said twice") }, "\(problems)")
        #expect(problems.contains { $0.hasPrefix("scope said twice") }, "\(problems)")
        #expect(problems.contains { $0.hasPrefix("unexpected") }, "\(problems)")
    }

    /// Choosing a space announces its name; choosing it again (the whole account) "All conversations"; Filter and sort's
    /// Unreads "Unread only", a tag beside it "Unread only, Tagged Work", All "Tagged Work", the tag off "All
    /// conversations"; the DMs view its name. Each is said once at medium priority, and choosing what is already chosen
    /// says nothing.
    @Test func scopeAndFilterChangesAreAnnounced() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, space: Self.spaceName, spaceChildren: [0]) { scene, account in
            try await scene.syncRoomAccountData(
                try RoomId("!room1:fabric.test"), type: "m.tag", content: #"{"tags":{"u.Work":{}}}"#, in: account.key)
        }
        let session = open.session
        let spaceId = try RoomId("!space:fabric.test")
        await open.scene.settle { session.list.offersTagFilterShortcut }

        // Act
        await open.scene.settled { session.chooseScope(.space(spaceId)) }
        await open.scene.settled { session.chooseScope(.all) }
        await open.scene.settled { session.chooseScope(.all) }
        Self.choose(L10n.listFilterUnreads(), in: session.list.filterMenu())
        Self.choose("Work", in: session.list.filterMenu())
        Self.choose(L10n.listFilterAll(), in: session.list.filterMenu())
        Self.choose("Work", in: session.list.filterMenu())
        await open.scene.settled { session.chooseView(.directMessages) }
        let requests = open.scene.announcements.requests
        await open.close()

        // Assert
        let work = L10n.a11yTaggedFilter(tag: UserText("Work"))
        #expect(
            requests.map(\.text) == [
                Self.spaceName, L10n.a11yAllConversations(), L10n.a11yUnreadOnly(), "\(L10n.a11yUnreadOnly()), \(work)", work,
                L10n.a11yAllConversations(), L10n.railDirectMessages(),
            ], "\(requests.map(\.text))")
        #expect(requests.allSatisfy { $0.priority == .medium }, "\(requests)")
    }

    /// Performs the item titled `title` of `menu`, or of its submenus, as a click does.
    static func choose(_ title: String, in menu: NSMenu) {
        for item in menu.items {
            if item.title == title, let action = item.action {
                NSApplication.shared.sendAction(action, to: item.target, from: item)
                return
            }
            if let submenu = item.submenu {
                choose(title, in: submenu)
            }
        }
    }
}

/// DESIGN.md 3.32.6's caps over what the recorder heard.
@MainActor
enum AnnouncementCaps {
    /// An announcement's event.
    enum Kind: Equatable {
        case newMessages, typing, scope, health, unexpected
    }

    /// How a test's announcements map to their events: typing lines and scope words by the texts the test drove, new
    /// messages by their words, health problems by their high priority.
    @MainActor
    struct Kinds {
        /// The typing lines the test drove.
        let typing: Set<String>
        /// The scope, view and filter words the test drove.
        let scope: Set<String>

        /// The event `request` announced.
        func kind(of request: RecordedAnnouncement) -> Kind {
            let text = AccessibilityAudit.normalised(request.text)
            if typing.contains(request.text) || typing.contains(text) {
                return .typing
            }
            if scope.contains(text) {
                return .scope
            }
            if text.localizedCaseInsensitiveContains("new message") {
                return .newMessages
            }
            return request.priority == .high ? .health : .unexpected
        }
    }

    /// What breaks 3.32.6's table in `requests`: new messages or typing closer than 5 s or at the wrong priority, a
    /// scope or health fact said twice or at the wrong priority, and words no event gives.
    static func problems(in requests: [RecordedAnnouncement], kinds: Kinds) -> [String] {
        var problems: [String] = []
        var last: [Kind: ContinuousClock.Instant] = [:]
        var said: [Kind: Set<String>] = [:]
        for request in requests {
            let kind = kinds.kind(of: request)
            let expected: VoiceOverPriority? =
                switch kind {
                case .newMessages, .scope: .medium
                case .typing: .low
                case .health: .high
                case .unexpected: nil
                }
            guard let expected else {
                problems.append("unexpected: \(request.text)")
                continue
            }
            if request.priority != expected {
                problems.append("\(kind) at \(request.priority) instead of \(expected): \(request.text)")
            }
            switch kind {
            case .newMessages, .typing:
                if let at = request.at, let previous = last[kind], at - previous < .seconds(5) {
                    let gap = (at - previous).components
                    let tenths = Int(gap.seconds) * 10 + Int(gap.attoseconds / 100_000_000_000_000_000)
                    problems.append("\(kind == .typing ? "typing" : "new messages") \(tenths / 10).\(tenths % 10) s apart: \(request.text)")
                }
                last[kind] = request.at ?? last[kind]
            case .scope, .health:
                if !said[kind, default: []].insert(AccessibilityAudit.normalised(request.text)).inserted {
                    problems.append("\(kind) said twice: \(request.text)")
                }
            case .unexpected:
                break
            }
        }
        return problems
    }
}
