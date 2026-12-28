import AppKit
import FabricComponents
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A poll's row (DESIGN.md C44, MSC3381): the card with the question, the hint, the answers with their marks, counts and
/// share bars, and the footer; results hidden on an open undisclosed poll; voting offered only where the room lets the
/// account send the response, as buttons that vote on their own click and as VoiceOver actions; End Poll… for the
/// poll's sender or a member who may remove other people's messages.
@MainActor
struct PollCardTests {
    static let event = try! EventId("$poll:example.org")
    /// The account.
    static let me = try! UserId("@me:example.org")
    /// The room's creator.
    static let alice = try! UserId("@alice:example.org")
    /// The width of the table the rows are laid out in.
    static let width: CGFloat = 640

    /// A poll by `sender` ("Bob" unless the account's) asking "Which day?" with Tuesday, Wednesday and Thursday, of
    /// `disclosure` and `maxSelections`, with `tally`.
    static func poll(
        disclosure: PollDisclosure = .disclosed, maxSelections: Int = 1, tally: PollTally?, own: Bool = false, faces: [String: [PollVoter]] = [:]
    ) throws -> TimelineItem {
        let header = EventHeader(
            event: event, sender: own ? me : try UserId("@bob:example.org"), senderLabel: .named(UserText(own ? "Me" : "Bob")),
            authorship: own ? .own : .others, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "16:30", edit: .unedited, reactions: [],
            thread: .none, authenticity: .notEncrypted)
        var item = PollItem(header: header, question: UserText("Which day?"), reply: .none)
        item.answers = [("tue", "Tuesday"), ("wed", "Wednesday"), ("thu", "Thursday")].map { PollItemAnswer(id: $0.0, text: UserText($0.1)) }
        item.disclosure = disclosure
        item.maxSelections = maxSelections
        item.tally = tally
        item.faces = faces
        return TimelineItem(id: .item(.event(event)), content: .poll(item))
    }

    /// A tally of `votes` per answer (Tuesday, Wednesday, Thursday), `state`, and the account's `own` vote.
    static func tally(_ votes: [Int], state: PollState = .open, own: OwnPollVote = .notVoted) -> PollTally {
        PollTally(
            answers: zip(["tue", "wed", "thu"], votes).map { PollAnswerVotes(answerID: $0.0, voters: $0.1) }, voters: votes.reduce(0, +), spoiled: 0, undecrypted: 0,
            state: state, ownVote: own)
    }

    /// The account's rules in a version 11 room Alice created with power levels `levels`.
    static func room(_ levels: String = "{}") throws -> RowRoomCapabilities {
        let rules = KnownRoomVersion.v11.rules
        let creators = try rules.creators(createSender: alice, content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let facts = try rules.powerLevels(from: try JSONDocument.parse(Array(levels.utf8)).root, creators: creators)
        return .read(RoomCapabilities(user: me, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: facts)), membership: .joined, encryption: .unencrypted))
    }

    /// An English context under `room`.
    static func context(_ room: RowRoomCapabilities) -> TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), room: room)
    }

    /// The drawing of `item` under `room`.
    static func drawing(_ item: TimelineItem, room: RowRoomCapabilities) -> RowDrawing {
        TimelineRowLines.drawing(for: item, width: width, height: 400, context: context(room), reveal: .resting)
    }

    /// A row of `item` laid out under `room`, reporting to `handler`.
    static func row(_ item: TimelineItem, room: RowRoomCapabilities, handler: any TimelineRowHandling) -> TimelineRowView {
        let height = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context(room), handler: handler))
        row.layoutSubtreeIfNeeded()
        return row
    }

    /// A poll is measured with the choice marks it draws: in a narrow thread an answer that fits without its mark wraps
    /// beside it, and the card and the row grow with it, so the total line stays inside the card (N28F-2: measured as if
    /// no mark were drawn, the 320 pt thread drew "3 votes" under the reply box).
    /// Mistake: the card or the row measured without the marks a person who may vote sees.
    @Test func aPollIsMeasuredWithTheChoiceMarksItDraws() throws {
        guard case .poll(var poll) = try Self.poll(tally: Self.tally([1, 1, 1])).content else {
            Issue.record("no poll")
            return
        }
        poll.answers = [("tue", "Tuesday afternoon in the long room"), ("wed", "Wednesday morning by the window"), ("thu", "Thursday")]
            .map { PollItemAnswer(id: $0.0, text: UserText($0.1)) }
        let item = TimelineItem(id: .item(.event(Self.event)), content: .poll(poll))
        let widths = stride(from: 160, through: 360, by: 2).map { CGFloat($0) }
        let card = PollCard(item: poll, voting: .offered, locale: Locale(identifier: "en_US"))

        let outside = widths.filter { width in
            var drawing = RowDrawing()
            card.draw(top: 0, textWidth: width, into: &drawing)
            guard let box = drawing.marks.first?.frame, let total = drawing.lines.first(where: { $0.text == card.footer })?.frame else {
                return true
            }
            return total.maxY > box.maxY
        }
        let rowsFollowTheCard = widths.allSatisfy { width in
            let grown = TimelineRowMetrics.measure(of: item, textHeight: 0, textWidth: width, pollVoting: .offered).height
                - TimelineRowMetrics.measure(of: item, textHeight: 0, textWidth: width, pollVoting: .denied).height
            return grown == PollCard.height(of: poll, textWidth: width, voting: .offered) - PollCard.height(of: poll, textWidth: width, voting: .denied)
        }

        #expect(outside.isEmpty, "the total line lies under the card at widths \(outside)")
        #expect(rowsFollowTheCard)
    }

    /// An open disclosed poll shows the question, "Choose one", each answer with its count and a share bar in proportion
    /// to its voters, the account's choice filled `accent` and Semibold, and "3 votes"; the card fits the 420 pt widest.
    @Test func openDisclosedPollShowsCountsBarsAndTheChoice() throws {
        let item = try Self.poll(tally: Self.tally([1, 2, 0], own: .voted(["wed"])))

        let drawing = Self.drawing(item, room: try Self.room())

        #expect(TimelineRowMetrics.kind(of: item) == .poll)
        #expect(drawing.lines.filter { $0.style == .pollQuestion }.map(\.text) == ["Which day?"])
        #expect(drawing.lines.filter { $0.style == .pollHint }.map(\.text) == ["Choose one", "3 votes"])
        #expect(drawing.lines.filter { $0.style == .pollCount }.map(\.text) == ["1", "2", "0"])
        #expect(drawing.lines.filter { $0.style == .pollOptionChosen }.map(\.text) == ["Wednesday"])
        let bars = drawing.marks.filter { $0.shape == .rounded(radius: 6, fill: .pollShareFill, edge: nil) }.map(\.frame.width)
        let rows = drawing.pollOptions.map(\.frame.width)
        #expect(try bars == [(checked(0, of: rows, "the options' widths") / 3).rounded(), (checked(1, of: rows, "the options' widths") * 2 / 3).rounded()])
        #expect(drawing.marks.contains { $0.shape == .rounded(radius: 8, fill: .accent, edge: nil) })
        #expect(drawing.pollOptions.map(\.state) == [.pressable, .pressable, .pressable])
        let card = try #require(drawing.marks.first { $0.shape == .rounded(radius: 8, fill: .cardBackground, edge: .hairline) })
        #expect(card.frame.width == PollCard.widest)
    }

    @Test(arguments: [CGFloat(320), 480, 780])
    func theWholeQuestionFitsBeforeTheAnswers(_ table: CGFloat) throws {
        guard case .poll(let source) = try Self.poll(tally: Self.tally([1, 2, 0])).content else { return }
        let question = "Which entrance should we use on Friday if the main gates are closed?\nhttps://example.org/a/long/address/that/wraps/in/a/thread"
        var poll = PollItem(header: source.header, question: UserText(question), reply: .none)
        poll.answers = source.answers
        poll.tally = source.tally
        let item = TimelineItem(id: .item(.event(Self.event)), content: .poll(poll))
        let drawing = TimelineRowLines.drawing(for: item, width: table, height: 800, context: Self.context(try Self.room()), reveal: .resting)
        let lines = drawing.lines.filter { $0.style == .pollQuestion }
        let last = try #require(lines.last)
        let firstAnswer = try #require(drawing.pollOptions.first)
        #expect(lines.count >= 3)
        #expect(lines.map(\.text).joined().filter { !$0.isWhitespace } == question.filter { !$0.isWhitespace })
        #expect(lines.allSatisfy { TimelineRowLines.measure($0.text, font: $0.style.font) <= $0.frame.width })
        #expect(last.frame.maxY < firstAnswer.frame.minY)
    }

    /// A49: in a narrow conversation an answer that does not fit beside its mark, its voters' faces and its count wraps
    /// above them, open or ended, so two answers that start alike never read the same: every answer's words are drawn at
    /// their whole width, on one line or on several.
    @Test(arguments: [false, true])
    func answersAreDrawnWholeInANarrowConversation(ended: Bool) throws {
        let voters = try ["@a:example.org", "@b:example.org", "@c:example.org"].map { PollVoter(user: try UserId($0), name: nil) }
        let state: PollState = ended ? .ended(by: try EventId("$end:example.org")) : .open
        var item = try Self.poll(tally: Self.tally([3, 3, 3], state: state, own: .voted(["tue"])), faces: ["tue": voters, "wed": voters, "thu": voters])
        let words = ["Tuesday morning before the design review", "Tuesday morning after the design review", "Thursday"]
        let expected = ended ? [
            words[0] + " · Tied winner · Your vote", words[1] + " · Tied winner", words[2] + " · Tied winner",
        ] : words
        if case .poll(var poll) = item.content {
            poll.answers = zip(["tue", "wed", "thu"], words).map { PollItemAnswer(id: $0.0, text: UserText($0.1)) }
            item = TimelineItem(id: item.id, content: .poll(poll))
        }
        let table = 236 + TimelineRowMetrics.textLeading + TimelineRowMetrics.trailingInset

        let drawing = TimelineRowLines.drawing(for: item, width: table, height: 600, context: Self.context(try Self.room()), reveal: .resting)
        let answers = drawing.lines.filter { [.pollOption, .pollOptionChosen, .pollOptionWinner].contains($0.style) }
        let rows = drawing.pollOptions.map(\.frame)
        let cut = zip(expected, rows).filter { text, row in
            let lines = answers.filter { row.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            let shown = lines.map(\.text).joined(separator: " ")
            let room = lines.reduce(CGFloat(0)) { $0 + $1.frame.width }
            let ideal = lines.reduce(CGFloat(0)) { $0 + TimelineRowLines.measure($1.text, font: $1.style.font) }
            return shown != text || room + 1 < ideal
        }.map(\.0)

        #expect(TimelineRowMetrics.textWidth(inTableOf: table) == 236)
        #expect(cut.isEmpty, "answers drawn cut short: \(cut); lines \(answers.map { ($0.text, $0.frame.width) })")
    }

    /// An open undisclosed poll shows no counts, bars or total, says "Results show when the poll ends" and still marks the
    /// account's choice. Once ended, the winner and the reader's vote appear as labels beside the results.
    @Test func undisclosedPollShowsNoCountsUntilEnded() throws {
        let open = try Self.poll(disclosure: .undisclosed, tally: Self.tally([1, 2, 0], own: .voted(["tue"])))
        let ended = try Self.poll(disclosure: .undisclosed, tally: Self.tally([1, 2, 0], state: .ended(by: try EventId("$end:example.org")), own: .voted(["tue"])))

        let openDrawing = Self.drawing(open, room: try Self.room())
        let endedDrawing = Self.drawing(ended, room: try Self.room())
        let openLabel = TimelineRowDescription(item: open, context: Self.context(try Self.room())).label

        #expect(openDrawing.lines.filter { $0.style == .pollCount }.isEmpty)
        #expect(!openDrawing.marks.contains { $0.shape == .rounded(radius: 6, fill: .pollShareFill, edge: nil) })
        #expect(openDrawing.lines.filter { $0.style == .pollHint }.map(\.text) == ["Choose one", "Results show when the poll ends"])
        #expect(openDrawing.lines.filter { $0.style == .pollOptionChosen }.map(\.text) == ["Tuesday"])
        #expect(!openLabel.contains("votes,") && !openLabel.contains("1 vote"))
        #expect(endedDrawing.lines.filter { $0.style == .pollCount }.map(\.text) == ["1", "2", "0"])
        #expect(endedDrawing.lines.filter { $0.style == .pollHint }.map(\.text) == ["Poll ended", "3 votes"])
        #expect(endedDrawing.lines.filter { $0.style == .pollOptionWinner }.map(\.text) == ["Wednesday · Winner"])
        #expect(endedDrawing.lines.filter { $0.style == .pollOptionChosen }.map(\.text) == ["Tuesday · Your vote"])
        #expect(!endedDrawing.marks.contains {
            if case .symbol(let glyph, _, _, _) = $0.shape { return glyph == .starFill || glyph == .checkmark }
            return false
        })
    }

    /// Voting follows the room's rules for the response's type: offered where the account reaches its level (buttons),
    /// unknown while the rules are not read (disabled buttons), denied below the level or on an ended poll (display only:
    /// no button, no empty mark, no vote action).
    @Test func pollVotingFollowsMembershipAndTheResponseLevel() throws {
        let open = try Self.poll(tally: Self.tally([1, 0, 0]))
        let ended = try Self.poll(tally: Self.tally([1, 0, 0], state: .ended(by: try EventId("$end:example.org"))))
        let below = try Self.room(#"{"events":{"org.matrix.msc3381.poll.response":50}}"#)
        let handler = PollRowHandler()

        let offered = Self.drawing(open, room: try Self.room())
        let notRead = Self.drawing(open, room: .notRead)
        let denied = Self.drawing(open, room: below)
        let over = Self.drawing(ended, room: try Self.room())
        let deniedRow = Self.row(open, room: below, handler: handler)
        let unknownRow = Self.row(open, room: .notRead, handler: handler)

        #expect(offered.pollOptions.map(\.state) == [.pressable, .pressable, .pressable])
        #expect(notRead.pollOptions.map(\.state) == [.disabled, .disabled, .disabled])
        #expect(denied.pollOptions.map(\.state) == [.display, .display, .display])
        #expect(over.pollOptions.map(\.state) == [.display, .display, .display])
        #expect(!denied.marks.contains { $0.shape == .rounded(radius: 7, fill: nil, edge: .metaText) })
        #expect(offered.marks.filter { $0.shape == .rounded(radius: 7, fill: nil, edge: .metaText) }.count == 3)
        #expect(deniedRow.pollOptionButtons.isEmpty)
        #expect(unknownRow.pollOptionButtons.map(\.isEnabled) == [false, false, false])
        #expect(!(deniedRow.accessibilityCustomActions() ?? []).contains { $0.name.hasPrefix("Vote for") })
        #expect(!(unknownRow.accessibilityCustomActions() ?? []).contains { $0.name.hasPrefix("Vote for") })
    }

    /// An upgraded room takes no more votes from anyone, an admin included: the answers are display only with no vote
    /// action, while the poll's sender is still offered End Poll… there, so a poll the upgrade froze can be closed.
    @Test func anUpgradedRoomTakesNoVotesButItsPollCanStillBeEnded() throws {
        let own = try Self.poll(tally: Self.tally([1, 0, 0]), own: true)
        guard case .read(let admin) = try Self.room(#"{"users":{"@me:example.org":100}}"#) else {
            Issue.record("no rules read")
            return
        }
        let upgraded = RowRoomCapabilities.read(
            RoomCapabilities(user: admin.user, powerReading: admin.powerReading, membership: admin.membership, encryption: admin.encryption, upgrade: .upgraded))
        let handler = PollRowHandler()

        let drawing = Self.drawing(own, room: upgraded)
        let row = Self.row(own, room: upgraded, handler: handler)
        let actions = TimelineRowAction.available(for: own, in: Self.context(upgraded))

        #expect(drawing.pollOptions.map(\.state) == [.display, .display, .display])
        #expect(row.pollOptionButtons.isEmpty)
        #expect(!(row.accessibilityCustomActions() ?? []).contains { $0.name.hasPrefix("Vote for") })
        #expect(actions.contains(.endPoll))
        #expect(drawing.pollEnd != nil)
    }

    /// A click on an answer votes for it, a click on the chosen one takes the vote back, and with several choices allowed
    /// an answer toggles inside the vote; laying the row out sends nothing and the buttons refuse the click that only
    /// brings Fabric forward.
    @Test func clickVotesAndAClickOnTheChoiceTakesItBack() throws {
        let single = try Self.poll(tally: Self.tally([1, 0, 0], own: .voted(["tue"])))
        let multiple = try Self.poll(maxSelections: 2, tally: Self.tally([1, 1, 0], own: .voted(["tue", "wed"])))
        let handler = PollRowHandler()
        let singleRow = Self.row(single, room: try Self.room(), handler: handler)
        let multipleRow = Self.row(multiple, room: try Self.room(), handler: handler)
        let before = handler.interactions

        singleRow.pollOptionButtons[1].performClick(nil)
        singleRow.pollOptionButtons[0].performClick(nil)
        multipleRow.pollOptionButtons[0].performClick(nil)
        multipleRow.pollOptionButtons[2].performClick(nil)

        #expect(before.isEmpty)
        #expect(handler.interactions == [.vote("wed"), .vote("tue"), .vote("tue"), .vote("thu")])
        #expect(singleRow.pollOptionButtons.allSatisfy { !$0.acceptsFirstMouse(for: nil) })
        #expect(singleRow.pollOptionButtons.allSatisfy { $0.cell?.accessibilityRole() == .radioButton })
    }

    /// VoiceOver reads the poll as one element (question, answer count, each answer with its count, the account's
    /// choice, the total) and offers a vote action per answer that votes as the click would.
    @Test func voiceOverReadsThePollAndVotesThroughActions() throws {
        let item = try Self.poll(tally: Self.tally([1, 2, 0], own: .voted(["wed"])))
        let handler = PollRowHandler()
        let row = Self.row(item, room: try Self.room(), handler: handler)

        let label = TimelineRowDescription(item: item, context: Self.context(try Self.room())).label
        let actions = (row.accessibilityCustomActions() ?? []).filter { $0.name.contains("Vote for") }
        _ = actions.first { $0.name == "Vote for \u{2068}Tuesday\u{2069}" }?.handler?()
        _ = actions.first { $0.name == "Remove Vote for \u{2068}Wednesday\u{2069}" }?.handler?()

        #expect(
            label
                == "Bob, 16:30, Poll, \u{2068}Which day?\u{2069}, 3 options, \u{2068}Tuesday\u{2069}, 1 vote, \u{2068}Wednesday\u{2069}, 2 votes, "
                + "\u{2068}Thursday\u{2069}, 0 votes, you voted \u{2068}Wednesday\u{2069}, 3 votes")
        #expect(actions.map(\.name) == ["Vote for \u{2068}Tuesday\u{2069}", "Remove Vote for \u{2068}Wednesday\u{2069}", "Vote for \u{2068}Thursday\u{2069}"])
        #expect(handler.interactions == [.vote("tue", selected: true), .vote("wed", selected: false)])
    }

    /// A vote on its way is marked as not sent yet (its mark `metaText`, the footer says so); one whose send failed leaves
    /// the vote the server has and says it was not sent.
    @Test func voteOnItsWayIsMarkedAndAFailedOneIsSaid() throws {
        let sending = try Self.poll(tally: Self.tally([0, 1, 0], own: .sending(["wed"])))
        let failed = try Self.poll(tally: Self.tally([1, 0, 0], own: .notSent(counted: ["tue"], attempted: ["thu"])))

        let sendingDrawing = Self.drawing(sending, room: try Self.room())
        let failedDrawing = Self.drawing(failed, room: try Self.room())

        #expect(sendingDrawing.lines.filter { $0.style == .pollHint }.map(\.text) == ["Choose one", "1 vote · Sending your vote…"])
        #expect(sendingDrawing.marks.contains { $0.shape == .rounded(radius: 8, fill: .metaText, edge: nil) })
        #expect(!sendingDrawing.marks.contains { $0.shape == .rounded(radius: 8, fill: .accent, edge: nil) })
        #expect(failedDrawing.lines.filter { $0.style == .pollFailure }.map(\.text) == ["Your vote wasn't sent. Choose an answer to try again."])
        #expect(failedDrawing.lines.filter { $0.style == .pollOptionChosen }.map(\.text) == ["Tuesday"])
        #expect(
            TimelineRowMetrics.height(of: failed, textHeight: 0, textWidth: 576) == TimelineRowMetrics.height(of: sending, textHeight: 0, textWidth: 576) + 18)
    }

    /// End Poll… is offered on an open poll to its sender where the room lets the account send the end, and on another
    /// person's poll only to a member who may remove other people's messages; never on an ended poll, nor where the end's
    /// type is refused.
    @Test func endPollIsOfferedToTheSenderAndToModeratorsOnly() throws {
        let own = try Self.poll(tally: Self.tally([0, 0, 0]), own: true)
        let others = try Self.poll(tally: Self.tally([0, 0, 0]))
        let ended = try Self.poll(tally: Self.tally([0, 0, 0], state: .ended(by: try EventId("$end:example.org"))), own: true)
        let moderator = try Self.room(#"{"users":{"@me:example.org":50}}"#)
        let refused = try Self.room(#"{"events":{"org.matrix.msc3381.poll.end":50}}"#)

        let offers = { (item: TimelineItem, room: RowRoomCapabilities) in TimelineRowAction.available(for: item, in: Self.context(room)).contains(.endPoll) }

        #expect(offers(own, try Self.room()))
        #expect(!offers(others, try Self.room()))
        #expect(offers(others, moderator))
        #expect(!offers(ended, try Self.room()))
        #expect(!offers(own, refused))
        #expect(!offers(own, .notRead))
        #expect(MessageMenu.groups(of: [.endPoll]).flatMap { $0 }.map(\.title) == ["End poll…"])
    }

    /// Rules read late redraw a poll whose End Poll… they change even when its voting stays: another person's poll, voted
    /// on in both, offers End Poll… only once the rules make the account a moderator, so the row is configured again.
    @Test func lateRulesThatChangeEndPollRedrawThePoll() throws {
        let others = try Self.poll(tally: Self.tally([0, 0, 0]))
        let member = Self.context(try Self.room())
        let moderator = Self.context(try Self.room(#"{"users":{"@me:example.org":50}}"#))

        let voting = [member, moderator].map { context -> PollVoting in
            guard case .poll(let poll) = others.content else {
                return .unknown
            }
            return PollCard.voting(of: poll, context: context)
        }
        let redrawn = TimelineRowView.drawsWhatItOffers(others, changedFrom: member, to: moderator)
        let unchanged = TimelineRowView.drawsWhatItOffers(others, changedFrom: member, to: member)

        #expect(voting == [.offered, .offered])
        #expect(PollCard.ending(of: others, context: member) == .notOffered)
        #expect(PollCard.ending(of: others, context: moderator) == .offered)
        #expect(redrawn)
        #expect(!unchanged)
    }

    /// An answer's share is written in the timeline's locale, not the Mac's: Egyptian Arabic's digits and percent sign
    /// under an `ar_EG` timeline, which no English Mac would give.
    @Test func theShareIsWrittenInTheTimelinesLocale() throws {
        let item = try Self.poll(tally: Self.tally([1, 2, 0]))
        let arabic = Locale(identifier: "ar_EG")
        let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: arabic, room: try Self.room())

        let drawing = TimelineRowLines.drawing(for: item, width: Self.width, height: 400, context: context, reveal: .resting)

        let share = (2.0 / 3.0).formatted(.percent.precision(.fractionLength(0)).locale(arabic))
        #expect(share != "67%")
        let wednesday = try checked(1, of: drawing.pollOptions, "the answers")
        #expect(wednesday.result?.contains(share) == true, "\(wednesday.result ?? "")")
    }

    /// A reused face takes its current answer's voter, and a face that no longer shows drops its old photo.
    @Test func pollFaceReuseClearsThePreviousVoter() throws {
        let gull = try UserId("@gull:example.org")
        let tern = try UserId("@tern:example.org")
        let uri = try MxcUri("mxc://example.org/gull")
        let photo = try RoomListAvatarTests.image()
        let first = try Self.poll(tally: Self.tally([1, 0, 0]), faces: ["tue": [PollVoter(user: gull, name: nil, avatar: uri)]])
        let second = try Self.poll(tally: Self.tally([0, 1, 0]), faces: ["wed": [PollVoter(user: tern, name: nil)]])
        let hidden = try Self.poll(disclosure: .undisclosed, tally: Self.tally([0, 1, 0]), faces: ["wed": [PollVoter(user: tern, name: nil)]])
        let context = Self.context(try Self.room())
        let handler = PollRowHandler()
        let row = Self.row(first, room: try Self.room(), handler: handler)

        let photos = [PersonPhoto(uri: uri, pixels: TimelinePeoplePhotos.rowPixels): photo]
        row.configure(TimelineRowConfiguration(item: first, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler, photos: photos))
        row.layoutSubtreeIfNeeded()
        let oldFace = try #require(row.shownPollFaces.first)
        let before = oldFace.content
        row.configure(TimelineRowConfiguration(item: second, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler, photos: photos))
        row.layoutSubtreeIfNeeded()
        let newFace = row.shownPollFaces.first
        let after = newFace?.content
        row.configure(TimelineRowConfiguration(item: hidden, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler, photos: photos))
        row.layoutSubtreeIfNeeded()

        #expect(before == .photo(photo))
        #expect(newFace === oldFace)
        #expect(after == .defaultAvatar(userID: tern))
        #expect(row.shownPollFaces.isEmpty)
        #expect(oldFace.content == .personNotKnown)
    }

    /// While results show, each answer draws its first three voters' 16 pt faces, the latest first, 4 pt apart and ending
    /// 6 pt before its count, and the timeline's pictures include theirs; an open undisclosed poll draws none and wants
    /// none. The row shows the faces above the answers' buttons, so a click on a face never votes, even for a button the
    /// row makes after its faces.
    @Test func votersShowAsUpToThreeFacesBeforeTheCountWhileResultsShow() throws {
        let voters = try (1...4).map { try UserId("@v\($0):example.org") }
        let picture = try MxcUri("mxc://example.org/v1")
        let faces = ["tue": voters.map { PollVoter(user: $0, name: nil) }, "wed": [PollVoter(user: voters[0], name: nil, avatar: picture)]]
        let open = try Self.poll(tally: Self.tally([4, 1, 0]), faces: faces)
        let hidden = try Self.poll(disclosure: .undisclosed, tally: Self.tally([4, 1, 0]), faces: faces)
        guard case .poll(var longer) = open.content else {
            Issue.record("not a poll")
            return
        }
        longer.answers.append(PollItemAnswer(id: "fri", text: UserText("Friday")))
        let longerItem = TimelineItem(id: open.id, content: .poll(longer))
        let handler = PollRowHandler()

        let drawing = Self.drawing(open, room: try Self.room())
        let hiddenDrawing = Self.drawing(hidden, room: try Self.room())
        let row = Self.row(open, room: try Self.room(), handler: handler)
        let shown = row.shownPollFaces.map(\.content)
        row.frame.size.height = TimelineRowMetrics.height(of: longerItem, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: Self.width))
        row.configure(
            TimelineRowConfiguration(item: longerItem, prepared: nil, textHeight: 0, image: nil, context: Self.context(try Self.room()), handler: handler))
        row.layoutSubtreeIfNeeded()

        #expect(drawing.pollFaces.map(\.user) == ["@v1:example.org", "@v2:example.org", "@v3:example.org", "@v1:example.org"])
        let rows = drawing.pollOptions.map(\.frame)
        let counts = drawing.lines.filter { $0.style == .pollCount }.map(\.frame)
        let tuesday = drawing.pollFaces.prefix(3).map(\.frame)
        let tuesdayRow = try checked(0, of: rows, "the answers' rows")
        let tuesdayCount = try checked(0, of: counts, "the counts")
        let wednesdayCount = try checked(1, of: counts, "the counts")
        let wednesdayFace = try checked(3, of: drawing.pollFaces, "the faces")
        #expect(tuesday.allSatisfy { $0.size == NSSize(width: 16, height: 16) && $0.midY == tuesdayRow.midY })
        #expect(tuesday.map { tuesdayCount.minX - $0.minX } == [62, 42, 22])
        #expect(wednesdayCount.minX - wednesdayFace.frame.maxX == 6)
        #expect(hiddenDrawing.pollFaces.isEmpty)
        #expect(TimelinePeoplePhotos.photos(of: open) == [picture])
        #expect(TimelinePeoplePhotos.photos(of: hidden).isEmpty)
        #expect(shown == [voters[0], voters[1], voters[2], voters[0]].map { AvatarContent.defaultAvatar(userID: $0) })
        let lowestFace = row.shownPollFaces.compactMap { row.subviews.firstIndex(of: $0) }.min() ?? -1
        let highestButton = row.pollOptionButtons.compactMap { row.subviews.firstIndex(of: $0) }.max() ?? Int.max
        #expect(row.pollOptionButtons.count == 4)
        #expect(highestButton < lowestFace)
    }
}

/// A row handler that records the interactions asked of it.
@MainActor
final class PollRowHandler: TimelineRowHandling {
    /// The interactions, in order.
    private(set) var interactions: [RowInteraction] = []

    /// Records nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// Records `interaction`.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        interactions.append(interaction)
    }

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}
