import FabricCore
import FabricE2EE
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import Foundation
import Testing

@testable import FabricPresentation

/// Every activity line's kind (DESIGN 3.8.8.1; edge and surface 1.8.5) and the lines no choice hides (3.8.8.2): the
/// table names each line the design lists with the kind it must have, and every kind has at least one line. A line with
/// no kind cannot be written: `ActivityLineKind.of` switches over every case with no default.
struct ActivityLineKindTests {
    /// The account reading the list.
    static let me = try! UserId("@me:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")

    /// One line of the design's table: what it says, the row, and the kind it must have.
    struct Line: CustomTestStringConvertible, Sendable {
        let says: String
        let content: TimelineItemContent
        let kind: ActivityLineKind

        var testDescription: String { says }
    }

    /// A header of an event `sender` sent, rooting a thread when `root`.
    static func header(from sender: UserId = bob, root: Bool = false) -> EventHeader {
        EventHeader(
            event: try! EventId("$line:example.org"), sender: sender, senderLabel: .named(UserText("Bob")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [],
            thread: root ? .root(replies: .exact(2), participation: .no) : .none, authenticity: .notEncrypted)
    }

    /// A state change line.
    static func change(_ change: StateChange, from sender: UserId = bob) -> TimelineItemContent {
        .stateChange(StateChangeItem(header: header(from: sender), change: change))
    }

    /// A membership line about `subject`.
    static func membership(_ kind: MembershipChangeKind, of subject: UserId = bob, by sender: UserId = bob) -> TimelineItemContent {
        change(.membership(MembershipChange(subject: subject, subjectName: nil, kind: kind, reason: nil)), from: sender)
    }

    /// The design's lines (3.8.8.1), in its order.
    static let lines: [Line] = [
        Line(says: "joined", content: membership(.joined), kind: .joinsAndLeaves),
        Line(says: "left", content: membership(.left), kind: .joinsAndLeaves),
        Line(says: "invited", content: membership(.invited, by: me), kind: .joinsAndLeaves),
        Line(says: "declined an invitation", content: membership(.declinedInvite), kind: .joinsAndLeaves),
        Line(says: "an invitation withdrawn", content: membership(.inviteWithdrawn, by: me), kind: .joinsAndLeaves),
        Line(says: "a third-party invitation sent", content: change(.thirdPartyInvite(UserText("ava@example.org"))), kind: .joinsAndLeaves),
        Line(says: "a third-party invitation cancelled", content: change(.thirdPartyInviteRevoked(UserText("ava@example.org"))), kind: .joinsAndLeaves),
        Line(says: "a third-party invitation gone to a person", content: membership(.thirdPartyInviteBound(UserText("ava@example.org"))), kind: .joinsAndLeaves),
        Line(says: "asked to join", content: membership(.knocked), kind: .joinsAndLeaves),
        Line(says: "asked again", content: membership(.knockedAgain), kind: .joinsAndLeaves),
        Line(says: "a request accepted", content: membership(.knockAccepted, by: me), kind: .joinsAndLeaves),
        Line(says: "a request declined", content: membership(.knockDeclined, by: me), kind: .joinsAndLeaves),
        Line(says: "a request withdrawn", content: membership(.knockWithdrawn), kind: .joinsAndLeaves),
        Line(says: "a membership Fabric does not know", content: membership(.other), kind: .joinsAndLeaves),
        Line(says: "a display name or picture changed", content: membership(.profileChanged(ProfileChange(name: .set(UserText("Bobby"), previous: UserText("Bob")), avatar: .unchanged))), kind: .profileChanges),
        Line(says: "removed", content: membership(.kicked, by: me), kind: .removalsAndBans),
        Line(says: "banned", content: membership(.banned, by: me), kind: .removalsAndBans),
        Line(says: "removed and banned", content: membership(.kickedAndBanned, by: me), kind: .removalsAndBans),
        Line(says: "unbanned", content: membership(.unbanned, by: me), kind: .removalsAndBans),
        Line(says: "a moderation policy rule added or removed", content: change(.policyRule(.user, .removed)), kind: .removalsAndBans),
        Line(says: "name set", content: change(.roomName(UserText("Plans"))), kind: .conversationChanges),
        Line(says: "name removed", content: change(.roomName(nil)), kind: .conversationChanges),
        Line(says: "topic set", content: change(.topic(UserText("Lunch"))), kind: .conversationChanges),
        Line(says: "topic removed", content: change(.topic(nil)), kind: .conversationChanges),
        Line(says: "picture changed", content: change(.avatar), kind: .conversationChanges),
        Line(says: "address changed", content: change(.canonicalAlias), kind: .conversationChanges),
        Line(says: "who can join", content: change(.joinRules), kind: .conversationChanges),
        Line(says: "who can read history", content: change(.historyVisibility), kind: .conversationChanges),
        Line(says: "permissions", content: change(.powerLevels), kind: .conversationChanges),
        Line(says: "the policy server set or turned off", content: change(.policyServer(nil)), kind: .conversationChanges),
        Line(says: "changed the pinned messages", content: change(.pinnedEvents), kind: .pins),
        Line(says: "This message was deleted.", content: .redacted(header()), kind: .deletedMessages),
        Line(says: "an event Fabric cannot show", content: .unsupported(header(), .malformed), kind: .unsupported),
    ]

    /// Each line has the kind the design gives it, and a visibility hiding that kind hides it and one hiding every other
    /// kind does not.
    @Test(arguments: lines)
    func eachLineHasItsKind(_ line: Line) {
        // Arrange
        let others = ActivityLineVisibility(hidden: Set(ActivityLineKind.allCases).subtracting([line.kind]))

        // Act
        let kind = ActivityLines.kind(of: line.content, account: Self.me)

        // Assert
        #expect(kind == line.kind)
        #expect(ActivityLines.hides(line.content, account: Self.me, under: ActivityLineVisibility(hidden: [line.kind])))
        #expect(!ActivityLines.hides(line.content, account: Self.me, under: others))
    }

    /// Every kind has at least one line in the table: a kind no line has would be a choice that hides nothing.
    @Test func everyKindHasALine() {
        // Arrange
        let kinds = Set(Self.lines.map(\.kind))

        // Act
        let missing = Set(ActivityLineKind.allCases).subtracting(kinds)

        // Assert
        #expect(missing.isEmpty, "kinds with no line: \(missing)")
    }

    /// A line no choice hides (3.8.8.2), with every kind hidden.
    struct Kept: CustomTestStringConvertible, Sendable {
        let says: String
        let content: TimelineItemContent

        var testDescription: String { says }
    }

    /// The lines 3.8.8.2 never hides, one per item.
    static let kept: [Kept] = [
        Kept(says: "You joined", content: membership(.joined, of: me, by: me)),
        Kept(says: "You left", content: membership(.left, of: me, by: me)),
        Kept(says: "You were invited", content: membership(.invited, of: me)),
        Kept(says: "Bob removed you", content: membership(.kicked, of: me)),
        Kept(says: "Bob banned you", content: membership(.banned, of: me)),
        Kept(says: "your own name or picture", content: membership(.profileChanged(ProfileChange(name: .set(UserText("Me"), previous: nil), avatar: .unchanged)), of: me, by: me)),
        Kept(says: "turned on encryption", content: change(.encryptionEnabled)),
        Kept(says: "created the room", content: change(.created)),
        Kept(says: "the conversation was replaced (tombstone)", content: change(.tombstone(nil))),
        Kept(says: "a call", content: .call(CallItem(header: header(), call: try! CallID("call-1"), event: .invited(.voice)))),
        Kept(says: "a verification line", content: .verificationRequest(header(), VerificationRequestLine(direction: .incoming, peer: UserText("Bob"), outcome: .open))),
        Kept(says: "waiting for its key", content: .awaitingDecryption(header())),
        Kept(says: "undecryptable", content: .undecryptable(header(), .unknown)),
        Kept(says: "from an unverified device", content: .fromUnverifiedDevice(header())),
        Kept(says: "a deleted message that has thread replies", content: .redacted(header(root: true))),
    ]

    /// Each line 3.8.8.2 lists shows with every kind hidden: it has no kind.
    @Test(arguments: kept)
    func neverHiddenWhateverIsChosen(_ line: Kept) {
        // Arrange
        let everythingHidden = ActivityLineVisibility(hidden: Set(ActivityLineKind.allCases))

        // Act
        let kind = ActivityLines.kind(of: line.content, account: Self.me)
        let hidden = ActivityLines.hides(line.content, account: Self.me, under: everythingHidden)

        // Assert
        #expect(kind == nil, "\(line.says) has the kind \(String(describing: kind))")
        #expect(!hidden)
    }

    /// Settings and a conversation's overrides decide the hidden kinds: an override wins in both directions, and a kind
    /// with none follows Settings (3.8.8.3).
    @Test func visibilityFollowsTheEffectiveChoice() {
        // Arrange
        let settings = ActivityLineSettings(hidden: [.joinsAndLeaves, .pins], origin: .readable)
        let conversation = ConversationActivityLines(overrides: [.joinsAndLeaves: .alwaysShow, .unsupported: .alwaysHide], origin: .readable)

        // Act
        let visibility = ActivityLineVisibility(settings: settings, conversation: conversation)

        // Assert
        #expect(visibility.hidden == [.pins, .unsupported])
        #expect(ActivityLineVisibility(settings: settings, conversation: .sameAsSettings).hidden == [.joinsAndLeaves, .pins])
    }
}
