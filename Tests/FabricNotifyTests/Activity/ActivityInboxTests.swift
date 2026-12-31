import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricNotify
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricVoIP
import FabricWork

import Testing

@Suite(.scratchDirectory)
struct ActivityInboxTests {
    private static let release = try! RoomId("!release:example.org")
    private static let ben = try! UserId("@ben:example.org")
    private static let ava = try! UserId("@ava:example.org")

    private func setUpDirectChat(_ owner: LedgerFixture) async throws {
        try await owner.createRoom(Self.release, members: [Self.ben])
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(
            #"{"type":"m.direct","content":{"@ben:example.org":["!release:example.org"]}}"#.utf8)).root)
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: .random(), in: &txn)
        }
    }

    @Test func aShortFollowUpKeepsTheUnreadRequestButNeverAWithdrawnLine() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await setUpDirectChat(owner)
        let request = TestEvent.text("$projector", from: Self.ben, "Can you bring the projector?")
        var location = TestEvent.text("$stairs", from: Self.ben, "By the stairs.")
        var thanks = TestEvent.text("$thanks", from: Self.ben, "Thanks!")
        location.originTimestamp += 1
        thanks.originTimestamp += 2
        try await owner.sync(Self.release, [request, location, thanks], origin: LedgerOrigins.live())
        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.read, ids: Set(before.groups.flatMap(\.members))), in: &txn)
        }
        let read = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.redact(Self.release, location.id)
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let group = try #require(before.groups.first)
        var visiting = ActivityQuery()
        visiting.unreadOnly = true
        visiting.reading = Set(group.members)
        let unread = visiting
        let reading = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(unread, in: snapshot) }
        try await owner.redact(Self.release, thanks.id)
        let withdrawn = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(unread, in: snapshot) }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.clear, ids: unread.reading), in: &txn)
        }
        let cleared = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(unread, in: snapshot) }
        await owner.release()
        #expect(reading.groups.first?.unread == 0 && reading.groups.first?.preview.target == group.preview.target)
        #expect(reading.groups.first?.precedingText.contains(UserText("By the stairs.")) == false)
        #expect(!withdrawn.groups.contains { $0.preview.target == group.preview.target })
        #expect(cleared.groups.isEmpty)
        #expect(group.unread == 3 && group.isOneToOne)
        #expect(group.open == .message(Self.release, request.id, thread: nil))
        #expect(group.preview.message == .text(UserText("Thanks!")))
        #expect(group.precedingText == [UserText("Can you bring the projector?"), UserText("By the stairs.")])
        #expect(read.groups.first?.unread == 0 && read.groups.first?.precedingText == group.precedingText)
        #expect(after.groups.first?.preview.message == .text(UserText("Thanks!")))
        #expect(!after.groups.flatMap(\.precedingText).contains(UserText("By the stairs.")))
    }

    @Test(arguments: [false, true])
    func aNewExchangeDoesNotBorrowAnOlderQuestion(interrupted: Bool) async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await setUpDirectChat(owner)
        let badges = TestEvent.text("$passes", from: Self.ben, "Did the badges arrive?")
        var answer = TestEvent.text("$here", from: LedgerFixture.me, "Yes")
        var piano = TestEvent.text("$piano", from: Self.ben, "Can we move the piano?")
        var detail = TestEvent.text("$concert", from: Self.ben, "For the concert.")
        answer.originTimestamp += 1
        piano.originTimestamp += interrupted ? 2 : 301_000
        detail.originTimestamp = piano.originTimestamp + 1
        let arrivals = interrupted ? [badges, answer, piano, detail] : [badges, piano, detail]
        try await owner.sync(Self.release, arrivals, origin: LedgerOrigins.live())
        let page = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        await owner.release()
        let group = try #require(page.groups.first)
        #expect(group.unread == 3)
        #expect(group.open == .message(Self.release, badges.id, thread: nil))
        #expect(group.preview.message == .text(UserText("For the concert.")))
        #expect(group.precedingText == [UserText("Can we move the piano?")])
    }

    @Test func aDirectFollowUpRequiresAConfirmedSendAndOnlyAppliesToItsOwnTurn() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await setUpDirectChat(owner)
        let note = TestEvent.text("$latest", from: Self.ben, "Is the stage ready?")
        var reply = TestEvent.text("$outside", from: LedgerFixture.me, "Yes")
        var later = TestEvent.text("$later", from: Self.ben, "What about the lights?")
        var followUp = TestEvent.text("$second", from: LedgerFixture.me, "Also ready")
        reply.originTimestamp += 1
        later.originTimestamp += 2
        followUp.originTimestamp += 3
        try await owner.sync(Self.release, [note, reply], origin: LedgerOrigins.live())
        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(placedLocalMessage, "$outside", effect: .changes([.outgoing: [.room(Self.release)]]))
        }
        let sent = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.sync(Self.release, [later], origin: LedgerOrigins.live())
        let next = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.sync(Self.release, [followUp], origin: LedgerOrigins.live())
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(placedLocalMessage, "$second", effect: .changes([.outgoing: [.room(Self.release)]]))
        }
        let original = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.read(ActivityQuery(), matching: { $0.message == .text(UserText("Is the stage ready?")) }, in: snapshot)
        }
        let current = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        await owner.release()

        #expect(before.groups.first?.reply == ActivityGroup.Reply.none)
        #expect(sent.groups.first?.reply == .wroteLast)
        #expect(sent.badge == before.badge && sent.groups.first?.unread == before.groups.first?.unread)
        #expect(next.groups.first?.reply == ActivityGroup.Reply.none)
        #expect(original.groups.first?.reply == ActivityGroup.Reply.none)
        #expect(current.groups.first?.reply == .wroteLast)
    }

    @Test func reasonSetsAndBadgeCountOccurrences() {
        var direct = ActivityPost()
        direct.conversation = .direct
        direct.addressed = .personalMention

        let directAndMention = direct.reasons

        #expect(directAndMention == [.personalMention, .direct])

        var settings = ActivitySources()
        settings.directMessages = false
        #expect(directAndMention.visible(with: settings) == .personalMention)

        var followed = ActivityPost()
        followed.inThread = true
        followed.wroteRoot = true
        #expect(followed.reasons == .thread)
        #expect(ActivityBadge.unread([directAndMention, followed.reasons, .reaction], countThreads: true) == .count(2))
        #expect(ActivityBadge.unread([followed.reasons, .reaction], countThreads: false) == .dot)
        #expect(ActivityBadge.unread([.reaction], countThreads: false) == .none)

        followed.follow = .off
        followed.addressed = .personalMention
        #expect(followed.reasons == .personalMention)
        var unrelated = ActivityPost()
        unrelated.inThread = true
        unrelated.addressed = .keyword
        #expect(unrelated.reasons.isEmpty)
    }

    /// Only the actual inviting member can supply the identity on an invitation.
    @Test(arguments: [true, false])
    func pendingInvitationUsesItsOwnSender(sharedRoom: Bool) async throws {
        let schema = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [BindingStandInModule.self, E2EEModule.self, VoIPModule.self, NotifyModule.self])
        let owner = try await LedgerFixture.make(projectsActivity: true, initialSchema: schema)
        let inbox = self.inbox(owner)
        if sharedRoom { try await owner.createRoom(RoomId("!studio:example.org"), members: [Self.ben]) }
        try await owner.invite(Self.release, from: Self.ben, events: [
            #"{"type":"m.room.member","state_key":"@ava:example.org","sender":"@ava:example.org","content":{"membership":"join","displayname":"Ava"}}"#,
            #"{"type":"m.room.member","state_key":"@ben:example.org","sender":"@ben:example.org","content":{"membership":"join","displayname":"Ben Li","avatar_url":"mxc://example.org/ben"}}"#,
            #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@ben:example.org","content":{"membership":"invite"}}"#,
        ])
        let page = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let found = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.read(ActivityQuery(), matching: { $0.actorLabel == .name(UserText("Ben Li")) }, in: snapshot)
        }
        await owner.release()
        let preview = try #require(page.groups.first?.preview)
        #expect(preview.actor == Self.ben && preview.actorLabel == .name(UserText("Ben Li")))
        #expect(preview.avatar?.rawValue == (sharedRoom ? "mxc://example.org/ben" : nil))
        #expect(found.groups.first?.preview == preview)
    }

    /// Joined rooms receive membership hints on ordinary messages. Only an outstanding invitation can
    /// change when the join is reported again.
    @Test func aRepeatedJoinOnlyRefreshesActivityWhileTheInvitationIsPending() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.invite(Self.release, from: Self.ben)
        let context = CommitContext(attention: .none, now: owner.instants.now, receivedAt: owner.instants.now)
        let join: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void = { txn throws(StoreFailure) in
            try LedgerFixture.membershipWrite(Self.release, .joined, epoch: 3, in: &txn)
        }

        let joined = try await owner.writer.write(.commandImport(.random()), context: context, join).record.changes
        let repeatJoin = try await owner.writer.write(.commandImport(.random()), context: context, join).record.changes
        let page = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        await owner.release()

        #expect(joined.scopes(of: .activityInbox).contains(.room(Self.release)))
        #expect(repeatJoin.scopes(of: .membership).contains(.room(Self.release)))
        #expect(repeatJoin.scopes(of: .activityInbox).isEmpty)
        #expect(page.groups.first?.preview.invitation == .joined)
        #expect(page.badge == .none)
    }

    @Test func onlyReceiptsThatMoveInboxAttentionRefreshActivity() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        try await owner.createRoom(Self.release, members: [Self.ben])
        let routine = TestEvent.text("$routine", from: Self.ben, "Meeting at noon")
        let mention = TestEvent.text("$personal", from: Self.ben, "Can you join?", mentions: [LedgerFixture.me])
        try await owner.sync(Self.release, [routine, mention], origin: LedgerOrigins.live())

        let earlier = try await owner.receipt(Self.release, at: routine.id)
        let unread = try await owner.read { snapshot throws(StoreFailure) in try ActivityInbox.badge(in: snapshot) }
        let changed = try await owner.receipt(Self.release, at: mention.id)
        let read = try await owner.read { snapshot throws(StoreFailure) in try ActivityInbox.badge(in: snapshot) }
        let replay = try await owner.receipt(Self.release, at: mention.id)
        await owner.release()

        #expect(earlier.scopes(of: .receipts).contains(.room(Self.release)))
        #expect(earlier.scopes(of: .activityInbox).isEmpty)
        #expect(unread == .count(1))
        #expect(changed.scopes(of: .activityInbox).contains(.room(Self.release)))
        #expect(read == .none)
        #expect(replay.scopes(of: .activityInbox).isEmpty)
    }

    @Test func ordinaryRoomTrafficAndReplayDoNotInflateTheInbox() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        let root = TestEvent.text("$release-root", from: LedgerFixture.me, "Plans")
        let ordinary = (0..<400).map { TestEvent.text("$ordinary-\($0)", from: Self.ben, "Routine post \($0)") }

        try await owner.sync(Self.release, [root] + ordinary, origin: LedgerOrigins.live())
        let empty = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }

        #expect(empty.badge == .none)
        #expect(empty.groups.isEmpty)

        let mention = TestEvent.text("$addressed", from: Self.ava, "Please approve", mentions: [LedgerFixture.me])
        let thread = TestEvent.text("$followed", from: Self.ben, "Ready", thread: root.id)
        let reaction = TestEvent.event("$quiet", from: Self.ben, type: "m.reaction",
                                       content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(root.id.rawValue), "key": "👍"]])
        try await owner.sync(Self.release, [mention, thread, reaction], origin: LedgerOrigins.live(since: "one"))
        try await owner.sync(Self.release, [mention, thread, reaction], origin: LedgerOrigins.live(since: "replay"))
        let active = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(active.badge == .count(2))
        #expect(active.tabs.mentions == .count(1))
        #expect(active.tabs.threads == .count(1))
        #expect(Set(active.groups.flatMap(\.members)) == ["$addressed", "$followed", "$quiet"])
        #expect(active.groups.first { $0.members == ["$quiet"] }?.unread == 0)
        #expect(active.groups.first { $0.members == ["$followed"] }?.preview.threadSubject == UserText("Plans"))
        #expect(active.groups.first { $0.members == ["$followed"] }?.open == .message(Self.release, thread.id, thread: root.id))
        try await owner.receipt(Self.release, at: mention.id)
        let reduced = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(reduced.badge == .count(1))
        #expect(reduced.groups.count == 3)

        try await owner.redact(Self.release, reaction.id)
        let afterRedaction = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(Set(afterRedaction.groups.flatMap(\.members)) == ["$addressed", "$followed"])
        let reopened = try await owner.reopened()
        #expect(try await reopened.read { snapshot throws(StoreFailure) in try ActivityInbox.badge(in: snapshot) } == .count(1))
        await reopened.release()
    }

    /// A homeserver may deliver more than one valid addition for the same actor, key and target.
    @Test func concurrentReactionAdditionsReadAsOneQuietOccurrence() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben])
        let root = TestEvent.text("$reaction-target", from: LedgerFixture.me, "Release notes")
        let relation: JSONValue = ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(root.id.rawValue), "key": "🎉"]]
        let first = TestEvent.event("$first-addition", from: Self.ben, type: "m.reaction", content: relation)
        let duplicate = TestEvent.event("$duplicate-addition", from: Self.ben, type: "m.reaction", content: relation)

        try await owner.sync(Self.release, [root, first, duplicate], origin: LedgerOrigins.live())
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityAttentionHandler.apply(.init(.unread, ids: [first.id.rawValue]), in: &txn)
        }
        let initial = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.redact(Self.release, duplicate.id)
        let one = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        try await owner.redact(Self.release, first.id)
        let none = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }

        #expect(initial.groups.map(\.members) == [[first.id.rawValue]])
        #expect(initial.groups.first?.unread == 0)
        #expect(one.groups.map(\.members) == initial.groups.map(\.members))
        #expect(initial.badge == .none && one.badge == .none)
        #expect(none.groups.isEmpty)
        await owner.release()
    }

    /// A personal mention at the root or in a reply begins participation without enrolling earlier replies.
    @Test func participationFollowsFutureRepliesAndHonorsExplicitOff() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        let addressed = TestEvent.text("$addressed-root", from: Self.ben, "For you", mentions: [LedgerFixture.me])
        let another = TestEvent.text("$another-root", from: Self.ben, "Current plans")
        let early = TestEvent.text("$early-reply", from: Self.ava, "Any update?", thread: another.id)
        let mention = TestEvent.text("$reply-mention", from: Self.ava, "Please review", mentions: [LedgerFixture.me], thread: another.id)
        let answer = TestEvent.text("$root-answer", from: Self.ava, "One answer", thread: addressed.id)
        let later = TestEvent.text("$later-reply", from: Self.ben, "One more update", thread: another.id)

        try await owner.sync(Self.release, [addressed, another, early, mention, answer, later], origin: LedgerOrigins.live())
        var threadView = ActivityQuery()
        threadView.types = .thread
        let threads = threadView
        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(threads, in: snapshot) }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityPreferences.setFollow(.off, root: another.id, room: Self.release, in: &txn)
        }
        let excluded = TestEvent.text("$unfollowed", from: Self.ava, "General follow-up", thread: another.id)
        let stillAddressed = TestEvent.text("$unfollowed-mention", from: Self.ben, "A question for you", mentions: [LedgerFixture.me], thread: another.id)
        try await owner.sync(Self.release, [excluded, stillAddressed], origin: LedgerOrigins.live(since: "unfollow"))
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let afterThreads = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(threads, in: snapshot) }

        #expect(Set(before.groups.flatMap(\.members)) == [answer.id.rawValue, mention.id.rawValue, later.id.rawValue])
        #expect(Set(afterThreads.groups.flatMap(\.members)) == Set(before.groups.flatMap(\.members)))
        #expect(Set(after.groups.flatMap(\.members)) == [addressed.id.rawValue, answer.id.rawValue, mention.id.rawValue,
                                                       later.id.rawValue, stillAddressed.id.rawValue])
        await owner.release()
    }

    /// Replies remain useful after the original question changes, without
    /// leaking the question after a redaction or a block.
    @Test(arguments: [false, true])
    func aDiscussionOnlyNamesItsCurrentReadableSubject(blocked: Bool) async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        let root = TestEvent.text("$taxi", from: Self.ava, "Need two cars?")
        let reply = TestEvent.text("$car-reply", from: Self.ben, "Yes", mentions: [LedgerFixture.me], thread: root.id)
        try await owner.sync(Self.release, [root, reply], origin: LedgerOrigins.live())
        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        #expect(before.groups.flatMap(\.members) == [reply.id.rawValue])
        var edit = TestEvent.event("$cab-edit", from: Self.ava, type: "m.room.message", content: [
            "msgtype": "m.text", "body": "* Need a taxi?", "m.new_content": ["msgtype": "m.text", "body": "Need a taxi?"],
            "m.relates_to": ["rel_type": "m.replace", "event_id": "$taxi"],
        ])
        edit.originTimestamp += 1
        try await owner.sync(Self.release, [edit], origin: LedgerOrigins.live(since: "edit"))
        let taxi: ActivitySearchPredicate = { $0.threadSubject == UserText("Need a taxi?") }
        let matches = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), matching: taxi, in: snapshot) }
        #expect(matches.groups.flatMap(\.members) == [reply.id.rawValue])
        if blocked {
            try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
                let author = try txn.intern(Self.ava)
                try txn.execute(ignoreRootSender, author, effect: .changes([.accountData: [.account]]))
            }
        } else {
            try await owner.redact(Self.release, root.id)
        }
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let remaining = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: taxi, in: snapshot) }
        #expect(remaining.isEmpty)
        #expect(after.groups.allSatisfy { $0.preview.threadSubject == nil })
        await owner.release()
    }

    /// A deleted root kept for its replies keeps its follow choice, which its menu offers as Slack's does, and an explicit
    /// off still wins over the sender's own thread.
    @Test func deletedRootKeepsItsFollowChoice() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        try await owner.createRoom(Self.release, members: [Self.ben])
        let root = TestEvent.text("$own-root", from: LedgerFixture.me, "Plans")
        let reply = TestEvent.text("$ben-reply", from: Self.ben, "Noted", thread: root.id)
        try await owner.sync(Self.release, [root, reply], origin: LedgerOrigins.live())
        try await owner.redact(Self.release, root.id)

        let read = { () async throws -> Bool? in
            try await owner.read { snapshot throws(StoreFailure) in
                try ActivityPreferences.follows(root.id, in: Self.release, by: LedgerFixture.me, snapshot: snapshot)
            }
        }
        let inherited = try await read()
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityPreferences.setFollow(.off, root: root.id, room: Self.release, in: &txn)
        }
        let turnedOff = try await read()

        #expect(inherited == true)
        #expect(turnedOff == false)
        await owner.release()
    }

    /// A sync gap fill uses the same pagination importer as history browsing, but only the former witnessed an arrival.
    @Test func notificationGapFillIsUnreadAndHistoryBrowsingStaysRead() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben])
        let witness = TestEvent.text("$start", from: Self.ben, "At the start")
        let edge = TestEvent.text("$live-end", from: Self.ben, "Back at the live end")
        try await owner.sync(Self.release, [witness], origin: LedgerOrigins.initialSkeleton())
        try await owner.sync(Self.release, [edge], limited: true, origin: LedgerOrigins.live())
        let gaps = try await owner.gaps(Self.release)
        let gap = try #require(gaps.last)
        let fetched = TestEvent.text("$recent-gap", from: Self.ben, "A recent mention", mentions: [LedgerFixture.me])
        let older = TestEvent.text("$history-gap", from: Self.ben, "An older mention", mentions: [LedgerFixture.me])

        try await owner.page(Self.release, gap: gap, [fetched], closing: false, origin: .pagination(.random(), .notificationGapFill))
        try await owner.page(Self.release, gap: gap, [older], closing: true, origin: .pagination(.random(), .visibleGap(Self.release)))
        let result = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }

        #expect(Set(result.groups.flatMap(\.members)) == [fetched.id.rawValue, older.id.rawValue])
        #expect(result.groups.first { $0.members == [fetched.id.rawValue] }?.unread == 1)
        #expect(result.groups.first { $0.members == [older.id.rawValue] }?.unread == 0)
        #expect(result.badge == .count(1))
        await owner.release()
    }

    /// A named view's sealed predicate and display preferences survive reopening the account.
    @Test func savedViewsKeepOrderAndRejectStaleResurrection() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        var filter = ActivityQuery()
        filter.senders = .apps
        filter.vipOnly = true
        filter.types = [.direct, .personalMention]
        filter.rooms = [Self.release]
        filter.scopes = [.conversation(Self.release), .tag("u.release/notes"), .unavailable("future/example")]
        filter.unreadOnly = true
        let named = ActivitySavedView(id: "catch-up", title: UserText("Catch up"), query: filter, dense: true)
        let hidden = ActivitySavedView(id: "mentions", title: UserText("Mentions"), query: ActivityQuery(), hidden: true)

        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try named.save(in: &txn)
            try hidden.save(in: &txn)
        }
        let reopened = try await owner.reopened()
        var renamed = named
        renamed.title = UserText("Today's mentions")
        let updated = renamed
        try await reopened.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try updated.save(in: &txn)
        }

        #expect(try await reopened.read { snapshot throws(StoreFailure) in try ActivitySavedView.read(in: snapshot) } == [updated, hidden])
        try await reopened.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivitySavedView.delete(named.id, in: &txn)
            try named.save(in: &txn)
        }
        #expect(try await reopened.read { snapshot throws(StoreFailure) in try ActivitySavedView.read(in: snapshot) } == [hidden])
        await reopened.release()
    }

    /// Queries read their own rows each time. Only tab counts can skip a pass over the same snapshot.
    @Test func changingTheSearchReusesCountsUntilAReceiptOrViewChange() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRooms([Self.release], members: [Self.ben])
        let mention = TestEvent.text("$counts", from: Self.ben, "Ready", mentions: [LedgerFixture.me])
        try await owner.sync(Self.release, [mention], origin: LedgerOrigins.live())
        let view = ActivitySavedView(id: "status", title: UserText("Status"), query: ActivityQuery())
        let initial = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.read(ActivityQuery(), views: [view], reusing: nil, in: snapshot)
        }
        let miss: ActivitySearchPredicate = { _ in false }

        let (filtered, fresh, fast, full, hidden) = try await owner.read { snapshot throws(StoreFailure) in
            let begin = snapshot.statementSteps
            let filtered = try inbox.read(ActivityQuery(), matching: miss, views: [view], reusing: initial.badges, in: snapshot)
            let fast = snapshot.statementSteps - begin
            let fresh = try inbox.read(ActivityQuery(), matching: miss, views: [view], reusing: nil, in: snapshot)
            let full = snapshot.statementSteps - begin - fast
            var changed = view
            changed.hidden = true
            let hidden = try inbox.read(ActivityQuery(), views: [changed], reusing: initial.badges, in: snapshot)
            return (filtered, fresh, fast, full, hidden)
        }
        _ = try await owner.receipt(Self.release, at: mention.id)
        let after = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.read(ActivityQuery(), views: [view], reusing: filtered.badges, in: snapshot)
        }
        await owner.release()

        #expect(initial.page.groups.count == 1 && filtered.page.groups.isEmpty)
        #expect(filtered.page == fresh.page)
        #expect(filtered.badges.saved == [view.id: .count(1)])
        #expect(fast < full)
        #expect(hidden.badges.saved.isEmpty && hidden.page.groups.count == 1)
        #expect(after.page.badge == .none && after.page.tabs.mentions == .none)
        #expect(after.badges.saved == [view.id: .none])
    }

    /// A saved badge counts all eligible members in its own scope and stays independent of the feed search.
    @Test func savedBadgeUsesItsBaselineAndKeepsQuietThreadDots() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        let other = try RoomId("!other:example.org")
        try await owner.createRooms([Self.release, other], members: [Self.ben])
        let owned = TestEvent.text("$badge-root", from: LedgerFixture.me, "Status")
        let replies = [TestEvent.text("$badge-a", from: Self.ben, "One", thread: owned.id),
                       TestEvent.text("$badge-b", from: Self.ben, "Two", thread: owned.id)]
        let mention = TestEvent.text("$badge-mention", from: Self.ben, "Three", mentions: [LedgerFixture.me])
        try await owner.sync(Self.release, [owned] + replies, origin: LedgerOrigins.live())
        try await owner.sync(other, [mention], origin: LedgerOrigins.live())
        var definition = ActivityQuery()
        definition.scopes = [.conversation(Self.release), .unavailable("future/scope")]
        let scoped = ActivitySavedView(id: "status", title: UserText("Status"), query: definition)
        definition.cleared = true
        let archived = ActivitySavedView(id: "archived", title: UserText("Archived"), query: definition)
        let saved = [scoped, archived]

        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.badges(for: saved, in: snapshot) }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ActivityPreferences.set(.countThreadReplies, to: false, in: &txn)
        }
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.badges(for: saved, in: snapshot) }

        #expect(before == [scoped.id: .count(2)])
        #expect(after == [scoped.id: .dot])
        await owner.release()
    }

    /// An invitation disappears from counts and selections when the account blocks invitations.
    @Test func blockingInvitationsRetractsFeedAndBadgeTogether() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.invite(Self.release, from: Self.ben)
        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }

        try await owner.setGlobalAccountData("m.invite_permission_config", content: #"{"default_action":"block"}"#)
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let matching = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), in: snapshot) }
        await owner.release()

        #expect(before.groups.map(\.open) == [.invitation(Self.release)])
        #expect(before.badge == .count(1))
        #expect(after.badge == .none && after.groups.isEmpty && matching.isEmpty)
    }

    /// The total covers all matching groups, even after a cursor, or if its final page disappears.
    @Test(arguments: [false, true])
    func pagedCountsIncludeEarlierGroups(oldestFirst: Bool) async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben])
        let messages = (0..<51).map { TestEvent.text("$page-\($0)", from: Self.ben, "Handoff", mentions: [LedgerFixture.me]) }
        try await owner.sync(Self.release, messages, origin: LedgerOrigins.live())
        var query = ActivityQuery()
        query.oldestFirst = oldestFirst
        let initial = query

        let first = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(initial, in: snapshot) }
        let boundary: ActivityCursor = try #require(first.more)
        query.after = boundary
        let next = query
        let last = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(next, in: snapshot) }
        let removed = try #require(last.groups.first?.members.first)
        try await owner.redact(Self.release, EventId(removed))
        let empty = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(next, in: snapshot) }

        #expect(first.groups.count == 50 && first.matchingGroups == 51)
        #expect(last.groups.count == 1 && last.matchingGroups == 51)
        #expect(empty.groups.isEmpty && empty.matchingGroups == 50)
        await owner.release()
    }

    /// A search can reach later pages and an older matching member of a group with a newer nonmatching preview.
    @Test func retainedSearchFiltersMembersBeforeGroupingAndPagesMatchingRows() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        let root = TestEvent.text("$search-thread", from: LedgerFixture.me, "Plans")
        let needle = UserText("Café handoff")
        let older = TestEvent.text("$search-older", from: Self.ben, "Café handoff", mentions: [LedgerFixture.me], thread: root.id)
        var newer = TestEvent.text("$search-newer", from: Self.ava, "An unrelated follow-up", mentions: [LedgerFixture.me], thread: root.id)
        newer.originTimestamp += 1
        let matching = (0..<53).map { TestEvent.text("$search-\($0)", from: Self.ben, "Café handoff", mentions: [LedgerFixture.me]) }
        let search: ActivitySearchPredicate = { $0.message == .text(needle) }
        try await owner.sync(Self.release, [root, older, newer] + matching, origin: LedgerOrigins.live())
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(acceptedReply, older.id.rawValue, effect: .changes([.activityInbox: [.room(Self.release)]]))
        }

        let all = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let first = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), matching: search, in: snapshot) }
        var next = ActivityQuery()
        let boundary: ActivityCursor = try #require(first.more)
        next.after = boundary
        let nextQuery = next
        let second = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(nextQuery, matching: search, in: snapshot) }
        let selection = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: search, in: snapshot) }
        try await owner.redact(Self.release, older.id)
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: search, in: snapshot) }

        let members = Set(matching.map(\.id.rawValue) + [older.id.rawValue])
        #expect(all.groups.first?.preview.message == .text(UserText("An unrelated follow-up")))
        #expect(all.groups.first?.reply == .earlier)
        let answered = (first.groups + second.groups).filter { $0.reply == .latest }
        #expect(answered.map(\.members) == [[older.id.rawValue]])
        #expect(first.badge == all.badge && first.tabs == all.tabs)
        #expect(first.groups.count == 50 && first.matchingGroups == 54)
        #expect(second.groups.count == 4 && second.matchingGroups == 54 && second.more == nil)
        #expect(Set((first.groups + second.groups).flatMap(\.members)) == members)
        #expect(Set(selection) == members)
        #expect(Set(after) == members.subtracting([older.id.rawValue]))
        await owner.release()
    }

    /// Equal timestamps can straddle a search batch. Include a large envelope that must
    /// take the individual read path and verify the order and exact bulk membership.
    @Test func searchingTiedOccurrencesKeepsEveryMatchExactlyOnce() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben])
        let events = (0..<273).map { index in
            let body = index == 15 ? "Proof " + String(repeating: "x", count: 5_000) : "Proof \(index)"
            return TestEvent.text("$proof-\(index)", from: Self.ben, body, mentions: [LedgerFixture.me])
        }
        let expected = events.map(\.id.rawValue).sorted(by: >)
        let matches: ActivitySearchPredicate = { preview in
            guard case .text(let text) = preview.message else { return false }
            return text.revealForDisplay().hasPrefix("Proof ")
        }
        try await owner.sync(Self.release, events, origin: LedgerOrigins.live())

        let page = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.read(ActivityQuery(), matching: matches, keepingAtLeast: 300, in: snapshot)
        }
        let selection = try await owner.read { snapshot throws(StoreFailure) in
            try inbox.matching(ActivityQuery(), search: matches, in: snapshot)
        }
        await owner.release()

        #expect(page.groups.flatMap(\.members) == expected)
        #expect(page.matchingGroups == expected.count)
        #expect(page.more == nil)
        #expect(selection.sorted(by: >) == expected)
    }

    /// An Activity row's pills read the people's names in the conversation as Slack's "@Name" pills, and say where they
    /// stand; a person this Mac holds nothing of reads as their user ID.
    @Test func searchingResolvesSenderNamesWithinEachRoomAndSnapshot() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        let art = try RoomId("!art:example.org")
        try await owner.createRooms([Self.release, art], members: [Self.ben])
        let work = TestEvent.text("$work", from: Self.ben, "Notes", mentions: [LedgerFixture.me])
        let canvas = TestEvent.text("$canvas", from: Self.ben, "Paint", mentions: [LedgerFixture.me])
        let frame = TestEvent.text("$frame", from: Self.ben, "Frame", mentions: [LedgerFixture.me])
        try await owner.sync(Self.release, [work], origin: LedgerOrigins.live())
        try await owner.sync(art, [canvas, frame], origin: LedgerOrigins.live())
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            let user = try txn.intern(Self.ben)
            try txn.execute(testDisplayWrite, Parameters(try txn.intern(Self.release), user, "Ben"), effect: .changes([.membership: [.room(Self.release)]]))
            try txn.execute(testDisplayWrite, Parameters(try txn.intern(art), user, "Benny"), effect: .changes([.membership: [.room(art)]]))
        }
        let filter: ActivitySearchPredicate = { $0.actorLabel == .name(UserText("Benny")) }

        let before = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: filter, in: snapshot) }
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            let user = try txn.intern(Self.ben)
            try txn.execute(testDisplayWrite, Parameters(try txn.intern(art), user, "B."), effect: .changes([.membership: [.room(art)]]))
        }
        let after = try await owner.read { snapshot throws(StoreFailure) in try inbox.matching(ActivityQuery(), search: filter, in: snapshot) }

        #expect(Set(before) == ["$canvas", "$frame"])
        #expect(after.isEmpty)
        await owner.release()
    }

    @Test func pillsReadThePeoplesNamesInTheConversation() async throws {
        let owner = try await LedgerFixture.make(projectsActivity: true)
        let inbox = self.inbox(owner)
        try await owner.createRoom(Self.release, members: [Self.ben, Self.ava])
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            let room = try txn.intern(Self.release)
            try txn.execute(testDisplayWrite, Parameters(room, try txn.intern(Self.ben), "Ben Okafor"), effect: .changes([.membership: [.room(Self.release)]]))
        }
        let zed = "@zed:example.org"
        let me = LedgerFixture.me.rawValue
        let html = #"<a href="https://matrix.to/#/\#(Self.ben.rawValue)">Ben</a> and <a href="https://matrix.to/#/\#(zed)">Zed</a>"#
            + #", <a href="https://matrix.to/#/\#(me)">Me</a>, please look"#
        let message = TestEvent.event(
            "$pills", from: Self.ava, type: "m.room.message",
            content: [
                "msgtype": "m.text", "body": "Ben and Zed, Me, please look", "format": "org.matrix.custom.html", "formatted_body": .string(html),
                "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]],
            ])
        try await owner.sync(Self.release, [message], origin: LedgerOrigins.live())

        let page = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(ActivityQuery(), in: snapshot) }
        let shown = page.groups.first { $0.members == ["$pills"] }?.preview

        let text: String? = if case .text(let words) = shown?.message { words.revealForDisplay() } else { nil }
        #expect(text == "@Ben Okafor and @zed:example.org, \(me), please look")
        #expect(shown?.pills.map(\.range) == [0..<11, 16..<32, 34..<(34 + me.utf16.count)])
        #expect(shown?.pills.map(\.isOwnMention) == [false, false, true])
        await owner.release()
    }

    private func inbox(_ owner: LedgerFixture) -> ActivityInbox {
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        return ActivityInbox(account: LedgerFixture.account, user: LedgerFixture.me, plaintext: owner.plaintext, vocabulary: words)
    }
}

/// The response belongs to one occurrence even after its thread gets another reply.
private let acceptedReply: some StoreStatement<String> = NotifyModule.statement(
    """
    INSERT INTO activity_reply (occurrence_id, txn_id, room_nid, delivery)
    SELECT occurrence_id, 'answer', room_nid, 2 FROM activity_occurrence WHERE occurrence_id = ?1
    """
)

private let ignoreRootSender: some StoreStatement<UserNid> = SyncModule.statement(
    "INSERT INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)"
)

private let placedLocalMessage: some StoreStatement<String> = SyncModule.statement(
    "INSERT INTO event_txn (txn_id, event_nid) SELECT event_id, event_nid FROM event_ref WHERE event_id = ?1"
)
