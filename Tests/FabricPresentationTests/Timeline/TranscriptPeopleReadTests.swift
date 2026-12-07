import FabricCore
import FabricRichText
import FabricStore
import FabricTestScratchTesting
import Foundation
import Observation
import Testing

@testable import FabricPresentation
@testable import FabricSync

/// What the timeline reads of people over a real account store (DESIGN C28, C39, C41): each sender's picture from their
/// member event, the words a keyword rule highlighted, and a direct conversation's intro titled by its person or
/// marked as a group.
@MainActor
@Suite(.scratchDirectory)
struct TranscriptPeopleReadTests {
    /// The room.
    static let room = try! RoomId("!people:example.org")
    /// A fixed instant.
    static let at: Int64 = 1_700_000_000_000

    /// A sender whose member event carries an `avatar_url` has it on their rows' headers and on the replies bar's
    /// repliers; a sender without one has none.
    @Test func sendersPictureIsReadFromTheirMemberEvent() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(
            Self.room, name: "People", members: [PresentationStore.bob],
            state: [Self.member("@alice:example.org", name: "Alice", avatar: "mxc://example.org/alice")])
        try await store.sync([
            TestMessage("$alice", in: Self.room, from: PresentationStore.alice, body: "hello", at: Self.at),
            TestMessage("$bob", in: Self.room, from: PresentationStore.bob, body: "hi", at: Self.at + 1_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let alice = timeline.content(of: "$alice")?.eventHeader?.senderAvatar
        let bob = timeline.content(of: "$bob")?.eventHeader
        await store.release()

        // Assert
        #expect(alice == (try MxcUri("mxc://example.org/alice")))
        #expect(bob != nil && bob?.senderAvatar == nil)
    }

    /// A message the account's keyword rule highlighted names the words it matched, which its body marks, and draws no
    /// badge, so it stays in its sender's run as Slack keeps a keyword alert (`messages/025`); a message highlighted with
    /// nothing in its body to mark keeps the badge and starts a run.
    @Test func keywordHighlightMarksTheWordsAndKeepsTheRun() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "People", members: [PresentationStore.alice])
        try await store.syncPushRules(
            #"{"global":{"content":[{"rule_id":"deploy","pattern":"deploy","enabled":true,"default":false,"actions":["notify",{"set_tweak":"highlight"}]}]}}"#)
        try await store.sync([
            TestMessage("$first", in: Self.room, from: PresentationStore.alice, body: "morning", at: Self.at),
            TestMessage("$keyword", in: Self.room, from: PresentationStore.alice, body: "the Deploy is done", at: Self.at + 10_000),
        ])

        // Act
        let rows = await TimelineProbe.open(store, room: Self.room).model.rows
        let keyword = rows.first { $0.id == .item(.event(try! EventId("$keyword"))) }

        // Assert
        let mentions = keyword?.content.messageItem?.mentionsOfYou
        #expect(mentions?.highlight == .highlighted)
        #expect(mentions?.keywords == ["Deploy"])
        #expect(mentions?.badge == .hidden)
        #expect(keyword?.placement.run == .continuation)
        await store.release()
    }

    /// The marked words come from the text the row draws, not the raw `body`: a reply whose legacy fallback alone holds
    /// the keyword (another client quoting a message about the deploy) is highlighted by the push rules over `body`, but
    /// its drawn text has no such word, so it names none and draws the badge, starting a run so its name row holds it; a
    /// reply that says the keyword itself marks it; a captioned picture, whose row draws no caption, draws the badge.
    @Test func keywordOnlyInWhatTheRowDoesNotDrawKeepsTheBadge() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "People", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.syncPushRules(
            #"{"global":{"content":[{"rule_id":"deploy","pattern":"deploy","enabled":true,"default":false,"actions":["notify",{"set_tweak":"highlight"}]}]}}"#)
        try await store.sync([
            TestMessage("$first", in: Self.room, from: PresentationStore.alice, body: "morning", at: Self.at),
            TestMessage("$fallback", in: Self.room, from: PresentationStore.alice, content: Self.fallbackOnlyReply, at: Self.at + 10_000),
            TestMessage("$own", in: Self.room, from: PresentationStore.alice, content: Self.replySayingIt, at: Self.at + 20_000),
            TestMessage("$picture", in: Self.room, from: PresentationStore.alice, content: Self.captionedPicture, at: Self.at + 30_000),
        ])

        // Act
        let rows = await TimelineProbe.open(store, room: Self.room).model.rows
        let row = { (id: String) in rows.first { $0.id == .item(.event(try! EventId(id))) } }
        let quoted = row("$fallback")
        let own = row("$own")
        let picture = row("$picture")

        // Assert
        let mentions = quoted?.content.messageItem?.mentionsOfYou
        #expect(mentions?.highlight == .highlighted)
        #expect(mentions?.keywords == [])
        #expect(mentions?.badge == .shown)
        #expect(quoted?.placement.run == .first)
        #expect(own?.content.messageItem?.mentionsOfYou.keywords == ["deploy"])
        #expect(own?.content.messageItem?.mentionsOfYou.badge == .hidden)
        #expect(picture?.content.mediaItem?.mentionsOfYou.highlight == .highlighted)
        #expect(picture?.content.mediaItem?.mentionsOfYou.badge == .shown)
        await store.release()
    }

    /// A picture's row draws its file name, never its caption, so a pill in a highlighted picture's caption says
    /// nothing on screen: a caption holding a pill of the account's user and one holding `@room` each keep the badge, as
    /// a picture with a plain caption does, and run on from the sender's message before it, since a mention no longer
    /// starts a run.
    @Test func captionPillsOfAHighlightedPictureKeepTheBadge() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "People", members: [PresentationStore.alice])
        try await store.syncPushRules(
            #"{"global":{"content":[{"rule_id":"deploy","pattern":"deploy","enabled":true,"default":false,"actions":["notify",{"set_tweak":"highlight"}]}]}}"#)
        try await store.sync([
            TestMessage("$first", in: Self.room, from: PresentationStore.alice, body: "morning", at: Self.at),
            TestMessage("$you", in: Self.room, from: PresentationStore.alice, content: Self.pictureNamingYou, at: Self.at + 10_000),
            TestMessage("$everyone", in: Self.room, from: PresentationStore.alice, content: Self.pictureNamingTheRoom, at: Self.at + 20_000),
        ])

        // Act
        let rows = await TimelineProbe.open(store, room: Self.room).model.rows
        let row = { (id: String) in rows.first { $0.id == .item(.event(try! EventId(id))) } }
        let pictures = [row("$you"), row("$everyone")]

        // Assert
        #expect(pictures[0]?.content.mediaItem?.caption?.mentions.users == [PresentationStore.me])
        #expect(pictures[1]?.content.mediaItem?.caption?.mentions.room == .present)
        #expect(pictures.map { $0?.content.mediaItem?.mentionsOfYou.highlight } == [.highlighted, .highlighted])
        #expect(pictures.map { $0?.content.mediaItem?.mentionsOfYou.badge } == [.shown, .shown])
        #expect(pictures.map { $0?.placement.run } == [.continuation, .continuation])
        await store.release()
    }

    /// A one-to-one conversation whose room carries its own name (a bridged DM's `m.room.name`) titles its intro with the
    /// person's name, as their rows name them, and carries that name for the line under the title; one with two other
    /// members is a group, with no one person.
    @Test func directIntroIsTitledByItsPersonAndGroupsAreMarked() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Bridged chat", state: [Self.member("@alice:example.org", name: "Alice Bridge", avatar: "mxc://example.org/alice")])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!people:example.org"]}"#)
        let group = try RoomId("!group:example.org")
        try await store.join(group, name: "Group", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!people:example.org","!group:example.org"]}"#)
        let frames = TestFrames()
        let direct = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        let grouped = TimelineModel(context: store.timelineContext(frames: frames), room: group, thread: .main)

        // Act
        direct.rowsShown()
        grouped.rowsShown()
        let one = await TranscriptPlacementTests.known(direct)
        let many = await TranscriptPlacementTests.known(grouped)

        // Assert
        let picture = try MxcUri("mxc://example.org/alice")
        #expect(one?.title == .plain(UserText("Alice Bridge")))
        #expect(one?.person == PresentationStore.alice && one?.personAvatar == picture && one?.isOneToOne == true)
        #expect(one?.personName == UserText("Alice Bridge"))
        #expect(many?.direct == true && many?.group == true && many?.person == nil && many?.isOneToOne == false)
        await store.release()
    }

    /// A reply to `$first` whose legacy fallback alone holds the keyword "deploy".
    static let fallbackOnlyReply =
        #"{"msgtype":"m.text","body":"> <@bob:example.org> the deploy is done\n\nok","m.relates_to":{"m.in_reply_to":{"event_id":"$first"}}}"#
    /// A reply to `$first` that says "deploy" itself, below a fallback.
    static let replySayingIt =
        #"{"msgtype":"m.text","body":"> <@bob:example.org> hi\n\nthe deploy is on","m.relates_to":{"m.in_reply_to":{"event_id":"$first"}}}"#
    /// A picture whose caption names the account's user in a pill and says "deploy".
    static let pictureNamingYou =
        #"{"msgtype":"m.image","body":"Me: the deploy board","format":"org.matrix.custom.html","formatted_body":"<a href=\"https://matrix.to/#/@me:example.org\">Me</a>: the deploy board","filename":"board.png","url":"mxc://example.org/board","m.mentions":{"user_ids":["@me:example.org"]}}"#
    /// A picture whose caption holds `@room` and says "deploy".
    static let pictureNamingTheRoom =
        #"{"msgtype":"m.image","body":"@room the deploy board","filename":"board.png","url":"mxc://example.org/board"}"#
    /// A picture whose caption says "deploy".
    static let captionedPicture = #"{"msgtype":"m.image","body":"the deploy board","filename":"board.png","url":"mxc://example.org/board"}"#

    /// A joined member event of `user` named `name` with the picture `avatar`.
    static func member(_ user: String, name: String, avatar: String) -> String {
        #"{"event_id":"$member-\#(name.count)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"\#(name)","avatar_url":"\#(avatar)"}}"#
    }
}
