import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Polls through the app as it ships, against real servers (DESIGN.md C44, MSC3381): votes are clicks on the card's
/// answers, End Poll… is the row's action with its alert answered, and what each person sees is read from each copy of
/// the app; the server's history says what went over the wire.
///
/// Breakage (2026-11-16, before the card): a poll read "Poll: Which day?" with no answers to click, so the first
/// settle ("Alice's card shows the answers") timed out.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PollCapabilityTests {
    static let answers = ["tue": "Tuesday", "wed": "Wednesday", "thu": "Thursday"]

    static func start(limit: Int64 = 1) -> JSONValue {
        [
            "org.matrix.msc1767.text": "Which day?\n1. Tuesday\n2. Wednesday\n3. Thursday",
            "org.matrix.msc3381.poll.start": [
                "kind": "org.matrix.msc3381.poll.disclosed", "max_selections": JSONValue(integerLiteral: limit),
                "question": ["org.matrix.msc1767.text": "Which day?"],
                "answers": [
                    ["id": "tue", "org.matrix.msc1767.text": "Tuesday"], ["id": "wed", "org.matrix.msc1767.text": "Wednesday"],
                    ["id": "thu", "org.matrix.msc1767.text": "Thursday"],
                ],
            ],
        ]
    }

    /// An unstable response to `poll` choosing `answers`.
    static func response(to poll: EventId, _ answers: [String]) -> JSONValue {
        ["m.relates_to": ["rel_type": "m.reference", "event_id": .string(poll.rawValue)], "org.matrix.msc3381.poll.response": ["answers": .array(answers.map { .string($0) })]]
    }

    /// Alice starts a poll; Alice and Carol vote by clicking in their own copies of the app, Bob votes from nio, Carol
    /// changes her vote, and Alice ends the poll with End Poll…; a vote Bob sends after the end does not count (a message
    /// he sends after it shows each copy has it). Both
    /// copies show the same final counts (Wednesday 2, Thursday 1), ended, with no answer left to press; the server holds
    /// one unstable response per click and Alice's unstable end.
    @Test(arguments: HomeserverKind.allCases)
    func threePeopleVoteOneChangesAndTheEndIsFinalForEveryone(_ homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await bob.createRoom(named: "Crit", members: [alice, carol])
            let aliceApp = try await scenario.launchApp()
            _ = try await aliceApp.signIn(alice)
            try await aliceApp.open(room)
            let carolApp = try await scenario.launchApp()
            _ = try await carolApp.signIn(carol)
            try await carolApp.open(room)
            let poll = try await scenario.server.sendEvent(type: "org.matrix.msc3381.poll.start", content: Self.start(), to: room, as: alice)
            for app in [aliceApp, carolApp] {
                try await app.settle("the card shows the answers") { app.pollAnswers(poll).count == 3 }
            }

            try await aliceApp.vote("wed", in: poll)
            try await carolApp.vote("tue", in: poll)
            _ = try await bob.sendRoomEvent(type: "org.matrix.msc3381.poll.response", content: Self.response(to: poll, ["wed"]), to: room)
            for app in [aliceApp, carolApp] {
                try await app.settle("three votes counted") { app.pollVotes(poll) == [1, 2, 0] }
            }
            try await carolApp.vote("thu", in: poll)
            for app in [aliceApp, carolApp] {
                try await app.settle("Carol's changed vote counted") { app.pollVotes(poll) == [0, 2, 1] && app.pollTally(poll)?.ownVote.chosen.count == 1 }
            }
            try await aliceApp.perform(.endPoll, on: poll)
            for app in [aliceApp, carolApp] {
                try await app.settle("the poll ended") { app.pollTally(poll)?.state != .open }
            }
            _ = try await bob.sendRoomEvent(type: "org.matrix.msc3381.poll.response", content: Self.response(to: poll, ["tue"]), to: room)
            let after = try await bob.sendText("Thanks all", to: room)
            for app in [aliceApp, carolApp] {
                try await app.settle("the message after Bob's late vote shown") { (try? app.shownItem(after)) != nil }
            }
            let history = try await scenario.server.contentHistory(of: room, as: bob.account)

            let responses = history.filter { $0.type == "org.matrix.msc3381.poll.response" }
            let ends = history.filter { $0.type == "org.matrix.msc3381.poll.end" }
            #expect(aliceApp.pollVotes(poll) == [0, 2, 1])
            #expect(carolApp.pollVotes(poll) == [0, 2, 1])
            #expect(aliceApp.pollTally(poll)?.ownVote == .voted(["wed"]))
            #expect(carolApp.pollTally(poll)?.ownVote == .voted(["thu"]))
            #expect(try aliceApp.rowView(of: poll, in: .conversation).pollOptionButtons.isEmpty)
            #expect(try carolApp.rowView(of: poll, in: .conversation).pollOptionButtons.isEmpty)
            #expect(responses.filter { $0.sender == alice.userID }.count == 1)
            #expect(responses.filter { $0.sender == carol.userID }.count == 2)
            #expect(responses.filter { $0.sender == bob.user }.count == 2)
            #expect(responses.allSatisfy { $0.content["m.relates_to.event_id"] == poll.rawValue && $0.content["m.relates_to.rel_type"] == "m.reference" })
            #expect(ends.map(\.sender) == [alice.userID])
            #expect(ends.map { $0.content["m.relates_to.event_id"] } == [poll.rawValue])
            #expect(aliceApp.prompts.confirmations.map(\.message) == ["End this poll?"])
        }
    }

    /// In an encrypted room Bob starts the poll from nio; Alice, whom Bob made a moderator, votes and ends it. tuwunel
    /// holds her vote and her end only as Megolm envelopes, related to the poll in the clear for the server, and no poll
    /// event of hers in the clear; nio decrypts them into her unstable response and end, and her card counts her vote
    /// and shows the poll ended.
    @Test func voteAndEndInAnEncryptedRoomLeaveOnlyEncrypted() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(
                prefix: "bob", extensions: CapabilityServer.crossSigningExtensions + CapabilityServer.mediaExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Vault", encryption: .encrypted, members: [alice])
            try await scenario.server.setPowerLevel(of: alice.userID, to: 50, in: room, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            let poll = try await bob.sendRoomEvent(type: "org.matrix.msc3381.poll.start", content: Self.start(), to: room)
            try await app.settle("the card shows the answers") { app.pollAnswers(poll).count == 3 }

            try await app.vote("wed", in: poll)
            try await app.settle("Alice's vote counted") { app.pollTally(poll)?.ownVote == .voted(["wed"]) }
            try await app.perform(.endPoll, on: poll)
            try await app.settle("the poll ended") { app.pollTally(poll)?.state != .open }

            let atServer = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let sealed = atServer.filter { $0.type == "m.room.encrypted" && $0.content["m.relates_to.event_id"] == poll.rawValue }
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type.hasPrefix("org.matrix.msc3381.poll.") }
            #expect(!atServer.contains { $0.type.contains("poll") })
            #expect(sealed.count == 2)
            #expect(sealed.allSatisfy { $0.content["algorithm"] == "m.megolm.v1.aes-sha2" && $0.content["m.relates_to.rel_type"] == "m.reference" })
            #expect(atNio.map(\.type) == ["org.matrix.msc3381.poll.response", "org.matrix.msc3381.poll.end"])
            #expect(atNio.map(\.decrypted) == [true, true])
            #expect(app.pollVotes(poll) == [0, 1, 0])
        }
    }

    /// In an encrypted room Alice starts one poll as a reply to Bob's message and one in its thread: tuwunel holds both
    /// only as Megolm envelopes whose relation is in the clear (the reply's `m.in_reply_to`, the thread's `m.thread` to
    /// the root), and no poll event of hers in the clear; nio decrypts both into her unstable poll starts.
    @Test func pollStartsAsAReplyAndInAThreadLeaveOnlyEncryptedWithTheirRelationInTheClear() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Vault", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            let message = try await bob.sendText("Where should we eat?", to: room)
            try await app.settle("Bob's message shown") { (try? app.shownItem(message)) != nil }
            let surface = try app.window.pane.composerSurface
            let composer = try #require(surface.composer)

            await app.act { _ = composer.beginReply(to: message, thread: .main) }
            try await app.choosePoll(in: surface)
            await app.type("Which place?", into: composer)
            await app.writeChoices(["Noodles", "Tacos"], in: surface)
            await app.pressReturn(in: composer)
            try await app.settle("the reply poll recorded") { composer.pollDraft == nil }
            await app.act { _ = composer.beginThread(root: message, rooting: .mayRoot) }
            try await app.choosePoll(in: surface)
            await app.type("Which time?", into: composer)
            await app.writeChoices(["Noon", "One"], in: surface)
            await app.pressReturn(in: composer)
            try await app.settle("the thread poll recorded") { composer.pollDraft == nil }
            try await app.settle("both polls reached nio") {
                ((try? await bob.roomEvents(in: room))?.filter { $0.sender == alice.userID && $0.type == "org.matrix.msc3381.poll.start" }.count ?? 0) == 2
            }

            let atServer = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let sealed = atServer.filter { $0.type == "m.room.encrypted" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type == "org.matrix.msc3381.poll.start" }
            #expect(!atServer.contains { $0.type.contains("poll") })
            #expect(sealed.contains { $0.content["m.relates_to.m.in_reply_to.event_id"] == message.rawValue && $0.content["m.relates_to.rel_type"] == nil })
            #expect(sealed.contains { $0.content["m.relates_to.rel_type"] == "m.thread" && $0.content["m.relates_to.event_id"] == message.rawValue })
            #expect(sealed.allSatisfy { $0.content["algorithm"] == "m.megolm.v1.aes-sha2" })
            #expect(atNio.map(\.decrypted) == [true, true])
            #expect(atNio.map { $0.content["org.matrix.msc3381.poll.start.question.org.matrix.msc1767.text"] } == ["Which place?", "Which time?"])
        }
    }

    /// Both clicks reach the same drawn row before the first response can appear.
    @Test func consecutivePressesCanFillAndThenChangeALimitedBallot() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await bob.createRoom(named: "Schedule", members: [alice, carol])
            let viewer = try await scenario.launchApp()
            _ = try await viewer.signIn(alice)
            try await viewer.open(room)
            let voter = try await scenario.launchApp()
            _ = try await voter.signIn(carol)
            try await voter.open(room)
            let event = try await bob.sendRoomEvent(type: "org.matrix.msc3381.poll.start", content: Self.start(limit: 2), to: room)
            try await voter.settle("the three choices appear") { voter.pollAnswers(event).count == 3 }
            for (first, second, expected) in [("tue", "wed", [1, 1, 0]), ("tue", "thu", [0, 1, 1]), ("wed", "thu", [0, 0, 0])] {
                let row = try voter.rowView(of: event, in: .conversation)
                let a = try #require(row.pollOptionButtons.first { $0.answer == first })
                let b = try #require(row.pollOptionButtons.first { $0.answer == second })
                await voter.act {
                    a.performClick(nil)
                    b.performClick(nil)
                }
                try await viewer.settle("the other account sees \(expected)") { viewer.pollVotes(event) == expected }
                if first == "tue" && second == "wed" {
                    // Toggling the first choice twice only changes the order of the selected IDs.
                    await voter.act {
                        a.performClick(nil)
                        a.performClick(nil)
                    }
                }
            }
            let responses = try await scenario.server.contentHistory(of: room, as: bob.account).filter {
                $0.sender == carol.userID && $0.type == "org.matrix.msc3381.poll.response"
            }
            #expect(responses.count == 3)
        }
    }

    /// Alice chooses Poll in the Add menu, types the question in the message box and two choices, and presses Return: the server
    /// holds one unstable poll start from her with the question and the answers, both copies of the app show it as a card
    /// with its two answers, and Carol's vote clicked in her copy is counted in Alice's.
    @Test(arguments: HomeserverKind.allCases)
    func pollFromTheAddMenuReachesTheServerAndIsVotedOn(_ homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await bob.createRoom(named: "Crit", members: [alice, carol])
            let aliceApp = try await scenario.launchApp()
            _ = try await aliceApp.signIn(alice)
            try await aliceApp.open(room)
            let carolApp = try await scenario.launchApp()
            _ = try await carolApp.signIn(carol)
            try await carolApp.open(room)
            let surface = try aliceApp.window.pane.composerSurface
            let composer = try #require(surface.composer)

            try await aliceApp.choosePoll(in: surface)
            await aliceApp.type("Which day?", into: composer)
            await aliceApp.writeChoices(["Tuesday", "Wednesday"], in: surface)
            await aliceApp.pressReturn(in: composer)
            try await aliceApp.settle("the poll started") {
                (try? aliceApp.window.timeline.displayed.contains { if case .poll = $0.content { true } else { false } }) == true
            }
            let started = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "org.matrix.msc3381.poll.start" }
            let poll = try #require(started.first?.event)
            try await carolApp.settle("Carol's card shows the answers") { carolApp.pollAnswers(poll).count == 2 }
            try await carolApp.vote("answer-2", in: poll)
            try await aliceApp.settle("Carol's vote counted in Alice's card") { aliceApp.pollVotes(poll) == [0, 1] }

            #expect(started.map(\.sender) == [alice.userID])
            #expect(started.first?.content["org.matrix.msc3381.poll.start.question.org.matrix.msc1767.text"] == "Which day?")
            #expect(started.first?.content["org.matrix.msc3381.poll.start.kind"] == "org.matrix.msc3381.poll.disclosed")
            #expect(started.first?.content["org.matrix.msc1767.text"] == "Which day?\n1. Tuesday\n2. Wednesday")
            #expect(aliceApp.pollAnswers(poll) == ["answer-1", "answer-2"])
            #expect(composer.pollDraft == nil)
            #expect(composer.textView.string.isEmpty)
        }
    }

    /// Where the room's power levels refuse Alice's poll start, the Add menu offers no Poll once her app has read them; in
    /// a room that takes it, it does.
    @Test func pollIsOfferedOnlyWhereTheRoomTakesThePollStart() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let open = try await bob.createRoom(named: "Crit", members: [alice])
            let closed = try await bob.createRoom(named: "Announcements", members: [alice])
            try await scenario.server.setEventLevel(of: "org.matrix.msc3381.poll.start", to: 100, in: closed, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let surface = try app.window.pane.composerSurface

            try await app.open(open)
            let inOpen = surface.addMenu().items.map(\.title)
            try await app.open(closed)
            try await app.settle("the room's power levels read") { !surface.addMenu().items.map(\.title).contains("Poll") }

            #expect(inOpen.contains("Poll"))
            #expect(!surface.addMenu().items.map(\.title).contains("Poll"))
        }
    }
}

extension CapabilityApp {
    /// Chooses Poll in `surface`'s Add menu, as a click on the item does.
    func choosePoll(in surface: ComposerSurfaceView) async throws {
        let menu = surface.addMenu()
        guard let index = menu.items.firstIndex(where: { $0.title == "Poll" }) else {
            throw MessageActionFailure.notOffered("Poll", offered: menu.items.map(\.title))
        }
        await act { menu.performActionForItem(at: index) }
    }

    /// Types `choices` into the poll editor's fields of `surface`, one field each, as a person's typing reports them.
    func writeChoices(_ choices: [String], in surface: ComposerSurfaceView) async {
        for (index, choice) in choices.enumerated() {
            await act {
                let field = surface.pollRow.fields[index]
                field.stringValue = choice
                surface.pollRow.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            }
        }
    }

    /// The answers of the poll `poll` as the conversation's row shows them; none while it is not a poll card.
    func pollAnswers(_ poll: EventId) -> [String] {
        guard let shown = try? shownItem(poll), case .poll(let item) = shown.content else {
            return []
        }
        return item.answers.map(\.id)
    }

    /// The results of the poll `poll` as the conversation's row shows them.
    func pollTally(_ poll: EventId) -> PollTally? {
        guard let shown = try? shownItem(poll), case .poll(let item) = shown.content else {
            return nil
        }
        return item.tally
    }

    /// The votes per answer of the poll `poll`, in its answer order; empty while it shows none.
    func pollVotes(_ poll: EventId) -> [Int] {
        pollTally(poll)?.answers.map(\.voters) ?? []
    }

    /// Clicks the answer `answer` of the poll `poll` in the conversation, as a person does; an answer the card offers no
    /// button for fails the test there.
    func vote(_ answer: String, in poll: EventId) async throws {
        let row = try rowView(of: poll, in: .conversation)
        guard let button = row.pollOptionButtons.first(where: { $0.answer == answer }), button.isEnabled else {
            throw MessageActionFailure.notOffered(answer, offered: row.pollOptionButtons.compactMap(\.answer))
        }
        await act { button.performClick(nil) }
    }
}
