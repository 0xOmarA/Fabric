import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Mentions of the account's user on timeline items (owner decision 16, answer 6; DESIGN C6; A123): which pills name the
/// user (the accent colour) and, kept apart, whether the account's push rules highlighted the message (the mention mark,
/// "mentions you" and the Mentions list's highlight records), evaluated by the one classification counts and PN use.
/// The room's creator is Alice, so she holds the power `@room` needs and Bob does not.
@MainActor
@Suite(.scratchDirectory)
struct OwnMentionTests {
    /// The room.
    static let room = try! RoomId("!mentions:example.org")
    /// A pill of the account's user.
    static let pillOfMe = #"<a href=\"https://matrix.to/#/@me:example.org\">Me</a>"#
    /// A pill of Bob.
    static let pillOfBob = #"<a href=\"https://matrix.to/#/@bob:example.org\">Bob</a>"#

    /// A received pill of the user names the user whether or not the push rules highlighted the message: with
    /// `m.mentions` listing the user it is highlighted too, with `m.mentions` leaving the user out (a bridged message)
    /// it is not; another person's pill and a pill inside the account's own message name no one.
    @Test func ownMentionPillIsAccentColoured() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            Self.message("$mentioned", from: PresentationStore.alice, html: "hi \(Self.pillOfMe)", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 1),
            Self.message("$bridged", from: PresentationStore.alice, html: "hi \(Self.pillOfMe)", mentions: "{}", at: 2),
            Self.message("$other", from: PresentationStore.alice, html: "hi \(Self.pillOfBob)", mentions: #"{"user_ids":["@bob:example.org"]}"#, at: 3),
            Self.message("$own", from: PresentationStore.me, html: "note to \(Self.pillOfMe)", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 4),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let facts = ["$mentioned", "$bridged", "$other", "$own"].map { timeline.content(of: $0)?.messageItem?.mentionsOfYou }
        await store.release()

        // Assert
        #expect(facts[0] == MentionsOfYou(pills: .naming(PresentationStore.me), highlight: .highlighted))
        #expect(facts[1] == MentionsOfYou(pills: .naming(PresentationStore.me), highlight: .notHighlighted))
        #expect(facts[2] == MentionsOfYou(pills: .none, highlight: .notHighlighted))
        #expect(facts[3] == .unmentioned)
        #expect(facts[1]?.pills.names(.user(PresentationStore.me)) == true)
        #expect(facts[1]?.pills.names(.user(PresentationStore.bob)) == false)
    }

    /// A message the push rules highlight without a pill of the user gets the mark alone: `m.mentions` naming the user, a
    /// keyword, and `@room` from Alice, who holds `notifications.room`; `@room` from Bob, below it, highlights nothing, and
    /// the account's own message never does. The keyword's message names the word it matched, which its body marks in
    /// place of the badge (`messages/025`); the others, with nothing in the body to mark, draw the badge.
    @Test func ownMentionWithoutPillShowsTheMentionMark() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.syncPushRules(
            #"{"global":{"content":[{"rule_id":"lunch","default":false,"enabled":true,"pattern":"lunch","actions":["notify",{"set_tweak":"highlight"}]}]}}"#)
        try await store.sync([
            Self.message("$mentionsOnly", from: PresentationStore.alice, html: "are you coming?", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 1),
            Self.message("$keyword", from: PresentationStore.bob, html: "lunch is ready", mentions: "{}", at: 2),
            Self.message("$roomByAlice", from: PresentationStore.alice, html: "everyone, look", mentions: #"{"room":true}"#, at: 3),
            Self.message("$roomByBob", from: PresentationStore.bob, html: "everyone, look", mentions: #"{"room":true}"#, at: 4),
            Self.message("$own", from: PresentationStore.me, html: "lunch for me", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 5),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let facts = ["$mentionsOnly", "$keyword", "$roomByAlice", "$roomByBob", "$own"].map { timeline.content(of: $0)?.messageItem?.mentionsOfYou }
        await store.release()

        // Assert
        #expect(facts[0] == MentionsOfYou(pills: .none, highlight: .highlighted))
        #expect(facts[1] == MentionsOfYou(pills: .none, highlight: .highlighted, keywords: ["lunch"]))
        #expect(facts[2] == MentionsOfYou(pills: .none, highlight: .highlighted))
        #expect(facts[3] == MentionsOfYou(pills: .none, highlight: .notHighlighted))
        #expect(facts[4] == .unmentioned)
        #expect(facts.prefix(3).map { $0?.badge } == [.shown, .hidden, .shown])
    }

    /// With the account's `.m.rule.is_user_mention` disabled, an `m.mentions`-only message gets neither fact, and a pill
    /// of the user keeps its accent without the mark.
    @Test func disabledUserMentionRuleHighlightsNothing() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.syncPushRules(Self.userMentionRuleDisabled)
        try await store.sync([
            Self.message("$mentionsOnly", from: PresentationStore.alice, html: "are you coming?", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 1),
            Self.message("$pill", from: PresentationStore.alice, html: "hi \(Self.pillOfMe)", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 2),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let mentionsOnly = timeline.content(of: "$mentionsOnly")?.messageItem?.mentionsOfYou
        let pill = timeline.content(of: "$pill")?.messageItem?.mentionsOfYou
        await store.release()

        // Assert
        #expect(mentionsOnly == MentionsOfYou(pills: .none, highlight: .notHighlighted))
        #expect(mentionsOnly?.ownMention == .doesNotMentionYou)
        #expect(pill == MentionsOfYou(pills: .naming(PresentationStore.me), highlight: .notHighlighted))
    }

    /// The highlight badge follows what the body shows: a highlighted message whose body shows `@room` or a pill of the
    /// user carries its mention in that yellow pill and draws no badge; one that mentions the user only through
    /// `m.mentions` (or `@room` declared without the pill) shows nothing of it, so it draws the badge; a message the rules
    /// did not highlight draws none, pill or not.
    @Test func onlyAHighlightNoPillShowsDrawsTheBadge() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            Self.message("$roomPill", from: PresentationStore.alice, html: "@room the review moves", mentions: #"{"room":true}"#, at: 1),
            Self.message("$roomDeclared", from: PresentationStore.alice, html: "the review moves", mentions: #"{"room":true}"#, at: 2),
            Self.message("$pill", from: PresentationStore.alice, html: "hi \(Self.pillOfMe)", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 3),
            Self.message("$mentionsOnly", from: PresentationStore.alice, html: "are you coming?", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 4),
            Self.message("$roomByBob", from: PresentationStore.bob, html: "@room look", mentions: #"{"room":true}"#, at: 5),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let facts = ["$roomPill", "$roomDeclared", "$pill", "$mentionsOnly", "$roomByBob"].map { timeline.content(of: $0)?.messageItem?.mentionsOfYou }
        await store.release()

        // Assert
        #expect(facts[0] == MentionsOfYou(pills: .none, highlight: .highlighted, roomPill: .present))
        #expect(facts.map { $0?.badge } == [.hidden, .shown, .hidden, .shown, .hidden])
    }

    /// Disabling `.m.rule.is_user_mention` while the timeline is shown re-reads the window: the mark goes.
    @Test func pushRuleChangeRereadsTheHighlight() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            Self.message("$mentionsOnly", from: PresentationStore.alice, html: "are you coming?", mentions: #"{"user_ids":["@me:example.org"]}"#, at: 1)
        ])
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.content(of: "$mentionsOnly")?.messageItem?.mentionsOfYou.highlight

        // Act
        try await store.syncPushRules(Self.userMentionRuleDisabled)
        await timeline.nextWindow()
        let after = timeline.content(of: "$mentionsOnly")?.messageItem?.mentionsOfYou.highlight
        await store.release()

        // Assert
        #expect(before == .highlighted)
        #expect(after == .notHighlighted)
    }

    /// Push rules whose `.m.rule.is_user_mention` is disabled.
    static let userMentionRuleDisabled =
        #"{"global":{"override":[{"rule_id":".m.rule.is_user_mention","default":true,"enabled":false,"conditions":[{"kind":"event_property_contains","key":"content.m\\.mentions.user_ids","value":"@me:example.org"}],"actions":["notify",{"set_tweak":"highlight"}]}]}}"#

    /// A store with the room joined by the account, Alice (its creator) and Bob.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Mentions", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// A formatted message of `sender` with `html` (its body the same text with each pill's name) and `m.mentions`
    /// `mentions`, the `at`-th of the room.
    static func message(_ id: String, from sender: UserId, html: String, mentions: String, at index: Int64) -> TestMessage {
        let body = html.replacingOccurrences(of: pillOfMe, with: "Me").replacingOccurrences(of: pillOfBob, with: "Bob")
        return TestMessage(
            id, in: room, from: sender,
            content: #"{"msgtype":"m.text","body":"\#(body)","format":"org.matrix.custom.html","formatted_body":"\#(html)","m.mentions":\#(mentions)}"#,
            at: 1_700_000_000_000 + index * 1_000)
    }
}
