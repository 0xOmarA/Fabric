import FabricTestViews
import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// One audited timeline row, its label without isolation marks.
struct AuditedRow {
    let label: String
    /// The custom actions' names.
    let actions: [String]
    let role: NSAccessibility.Role?
    let element: any NSAccessibilityProtocol
}

/// The timeline's accessibility in process (ES 1.8.9, E8, C102): the audit over real row views, the announcement rate
/// limit under a flood, and focus that survives window shifts.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineAccessibilityTests {
    static let room = try! RoomId("!a11y:example.org")

    /// An event at `second` seconds past the base time.
    static func event(_ id: String, from sender: UserId = ListsStore.alice, type: String = "m.room.message", content: String, at second: Int64, stateKey: String? = nil)
        -> ListsMessage
    {
        ListsMessage(id, in: room, from: sender, type: type, content: content, at: 1_700_000_100_000 + second * 1_000, stateKey: stateKey)
    }

    /// `text` without the bidirectional isolation marks FabricStrings puts around user text.
    static func withoutIsolation(_ text: String) -> String {
        text.replacing("\u{2068}", with: "").replacing("\u{2069}", with: "")
    }

    /// The audit's events after its gap: a message with a link, an own message and its edit, a reaction, an unknown
    /// type and a malformed message.
    static func auditEvents() -> [ListsMessage] {
        [
            event("$hello", content: #"{"msgtype":"m.text","body":"see https://example.org now"}"#, at: 2),
            event("$mine", from: ListsStore.me, content: #"{"msgtype":"m.text","body":"tpyo"}"#, at: 3),
            event(
                "$fix", from: ListsStore.me,
                content: #"{"msgtype":"m.text","body":"* typo","m.new_content":{"msgtype":"m.text","body":"typo"},"m.relates_to":{"rel_type":"m.replace","event_id":"$mine"}}"#,
                at: 4),
            event("$like", from: ListsStore.me, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$hello","key":"👍"}}"#, at: 5),
            event("$custom", type: "org.example.custom", content: #"{"body":"custom"}"#, at: 6),
            event("$bad", content: #"{"msgtype":"m.text","body":42}"#, at: 7),
        ]
    }

    /// The row of `event` in the window, by ID.
    static func row(_ event: String) -> TimelineRowID {
        .item(.event(try! EventId(event)))
    }

    /// A timeline of every row kind (a gap, a state change, messages from Alice and from the user, an edit, a
    /// reaction, an unknown event type and a malformed message) audited at every scroll position: every
    /// interactive element has a role and a label; every row reads its sender, time and text with "edited" and the
    /// reactions where they apply; each row offers exactly its actions; links are link children; and performing Reply
    /// on Alice's message reaches the app's reply action.
    @Test func accessibilityAuditFindsLabelsAndActionsOnEveryRow() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Audit", members: [ListsStore.alice])
        try await store.syncLimited([Self.event("$topic", type: "m.room.topic", content: #"{"topic":"Audits"}"#, at: 1, stateKey: "")], prevBatch: "older")
        try await store.sync(Self.auditEvents())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { !window.pagination.demands.isEmpty && model.backward == .idle && window.scheduler.state == .paused }
        let table = window.timeline.table
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        var findings: [AuditFinding] = []
        var rows: [TimelineRowID: AuditedRow] = [:]
        var unlabelledRows = 0
        var links: [String] = []
        var buttons: [String] = []

        var y: CGFloat = 0
        repeat {
            clip.scroll(to: NSPoint(x: 0, y: y))
            window.layout()
            let report = AccessibilityAudit.audit(window.window.contentView)
            findings += report.findings
            for element in report.elements {
                if let row = element.element as? TimelineRowView, let item = row.item {
                    rows[item.id] = AuditedRow(label: Self.withoutIsolation(element.label), actions: element.actions, role: element.role, element: element.element)
                } else if element.role == .link {
                    links.append(element.label)
                } else if element.role == .button {
                    buttons.append(element.label)
                }
            }
            for view in window.rowViews().values {
                unlabelledRows += (view.accessibilityLabel() ?? "").isEmpty ? 1 : 0
            }
            y += clip.bounds.height / 2
        } while y < table.bounds.height
        let hello = try #require(rows[Self.row("$hello")])
        let reply = hello.element.accessibilityCustomActions()?.first { $0.name == "Reply" }
        let replied = reply?.handler?() ?? false

        #expect(findings.isEmpty, "\(findings)")
        #expect(Set(rows.keys) == Set(window.timeline.displayed.filter { !TimelineRowAction.available(for: $0, capabilities: .member, room: .notRead).isEmpty }.map(\.id)))
        #expect(unlabelledRows == 0)
        #expect(rows.values.allSatisfy { $0.role == .group && !$0.label.isEmpty })
        #expect(hello.label.hasPrefix("Alice, "))
        #expect(hello.label.contains("see https://example.org now"))
        #expect(TypingLineTests.withoutIsolates(hello.label).contains("You reacted with Thumbs Up"), "\(hello.label)")
        #expect(hello.actions == ["Reply", "React", "View Reactions", "Reply in Thread", "Mark Unread from Here", "Copy", "Copy Link", "Forward…", "View Source", "Report message…", "Show Profile"])
        #expect(rows[Self.row("$mine")]?.label.contains("typo, edited") == true)
        #expect(rows[Self.row("$mine")]?.actions == ["Reply", "React", "Reply in Thread", "Edit", "Mark Unread from Here", "Copy", "Copy Link", "Forward…", "Delete", "View Source", "Show Profile"])
        #expect(rows[Self.row("$topic")]?.label.contains("changed the topic to Audits") == true)
        #expect(rows[Self.row("$topic")]?.actions == ["Copy Link", "View Source", "Show Profile"])
        #expect(rows[Self.row("$custom")]?.label.contains("Unsupported or invalid event") == true)
        #expect(rows[Self.row("$bad")]?.label.contains("Unsupported or invalid event") == true)
        #expect(!rows.values.contains { $0.label.contains("Load missing") || $0.actions.contains("Try Again") })
        #expect(!buttons.contains { $0.contains("Load missing") })
        #expect(links.contains("https://example.org"))
        #expect(replied)
        #expect(window.actions.performed == [PerformedAction(action: .reply, row: Self.row("$hello"))])
        window.close()
        await store.release()
    }

    /// The same AppKit table is reused after changing accounts and rooms. A deferred
    /// announcement must never name the previous room's sender in the destination.
    @Test func leavingConversationClearsQueuedSpeech() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Flood", members: [ListsStore.alice])
        try await store.sync([Self.event("$first", content: #"{"msgtype":"m.text","body":"start"}"#, at: 0)])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        window.publisher.windowChanged(.keyAndVisible)
        let sender = SenderLabel.named(UserText("Alice"))
        window.announcer.messagesArrived([sender], from: window.timeline.table)
        window.announcer.messagesArrived([sender], from: window.timeline.table)
        window.timeline.hide()
        await window.time.advance(by: NewMessageAnnouncer.interval)
        await window.announcer.settled()
        #expect(window.poster.announcements == ["New message from \u{2068}Alice\u{2069}"])
        window.close()
        await store.release()
    }

    /// One hundred messages from Alice arrive over ten seconds in the focused room while VoiceOver runs, ten a second
    /// through the real timeline: the first second's ten are announced at once, the rest in two counted announcements
    /// each exactly 5 s after the one before, so no two come within 5 s and together they account for every message
    /// (C102). Each announcement is stamped with the window's clock when the announcer makes it; the announcer's own
    /// limits for single messages are `NewMessageAnnouncerTests`.
    @Test func messageFloodStaysWithinAnnouncementLimit() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Flood", members: [ListsStore.alice])
        try await store.sync([Self.event("$first", content: #"{"msgtype":"m.text","body":"start"}"#, at: 0)])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        window.publisher.windowChanged(.keyAndVisible)
        let start = window.clock.now()
        window.poster.stamp = { window.clock.now() }

        for second in 0..<10 {
            await window.time.advance(by: .seconds(1))
            let ids = (0..<10).map { "$flood\(second * 10 + $0)" }
            try await store.sync(
                ids.enumerated().map { offset, id in
                    Self.event(id, content: #"{"msgtype":"m.text","body":"flood \#(id)"}"#, at: 10 + Int64(second * 10 + offset))
                })
            await window.run { window.timeline.displayed.last?.id == Self.row(ids[9]) && window.scheduler.state == .paused }
        }
        let beforeTheLastFlush = window.poster.announcements.count
        let sleepingBeforeTheLastFlush = window.time.sleeperCount
        await window.time.advance(by: .seconds(1))
        try #require(window.time.sleeperCount == sleepingBeforeTheLastFlush - 1, "the deferred announcement woke at the end of its interval")
        await window.announcer.settled()
        let offsets = window.poster.announcedAt.map { $0 - start }
        let gaps = zip(offsets.dropFirst(), offsets).map { $0 - $1 }

        #expect(beforeTheLastFlush == 2)
        #expect(window.poster.announcements == [10, 40, 50].map { "\($0) new messages from \u{2068}Alice\u{2069}" })
        #expect(offsets == [.seconds(1), .seconds(6), .seconds(11)])
        #expect(gaps.allSatisfy { $0 >= NewMessageAnnouncer.interval })
        window.close()
        await store.release()
    }
}
