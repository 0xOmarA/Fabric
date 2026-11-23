import AppKit
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// The sender's side of a withheld key (DESIGN C48, the message menu's last section): a message the account sent that some
/// people's devices cannot read names them under its delivery row, each with what the user can do, and never alarms on the
/// row itself. Rows are not clickable; VoiceOver reads each row's sentence and its fix together.
@MainActor
struct UnreadableMenuRowsTests {
    /// A person by localpart.
    static func person(_ name: String, _ reason: UnreadableReason) -> UnreadablePerson {
        UnreadablePerson(user: try! UserId("@\(name):example.org"), name: UserText(name), reason: reason)
    }

    /// The text with the isolation marks names are wrapped in taken out.
    static func plain(_ text: String?) -> String {
        (text ?? "").filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// A message the account sent, placed.
    static func ownMessage() throws -> TimelineItem {
        let event = try EventId("$sent:example.org")
        let header = EventHeader(
            event: event, sender: try UserId("@me:example.org"), senderLabel: .named(UserText("Me")), authorship: .own,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .decrypted(.verified))
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "plans"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(item))
    }

    /// A message sent from this Mac while it is not verified (the owner's report 9): the first row says some people may not
    /// see it, in a short title, with the reason under it; with no way to verify given it is informative only.
    @Test func aMessageFromAnUnverifiedMacSaysSomePeopleMayNotSeeIt() {
        // Arrange
        let people = [Self.person("me", .sentFromUnverifiedMac), Self.person("bob", .unsignedDevices(1))]

        // Act
        let rows = MessageMenuReceipts.rows(of: people)

        // Assert
        #expect(rows.first.map { Self.plain($0.title) } == "Some people may not see this message")
        #expect(rows.first?.subtitle == "This Mac isn't verified. Choose to verify it.")
        #expect(rows.first?.isEnabled == false)
        #expect(rows.count == 2)
    }

    /// The same row with a way to verify (the critic's A125): an ordinary working item, drawn in the menu's ink rather than
    /// dimmed, whose choice starts verifying this Mac.
    @Test func theUnverifiedMacRowIsAWorkingItemThatStartsVerifying() {
        // Arrange
        var verifies = 0
        let people = [Self.person("me", .sentFromUnverifiedMac)]

        // Act
        let rows = MessageMenuReceipts.rows(of: people) { verifies += 1 }
        let row = rows.first
        let target = row?.target as? VerifyThisMacTarget
        target?.choose(row)

        // Assert
        #expect(rows.count == 1, "the account itself is never counted as one more person: \(rows.map(\.title))")
        #expect(row?.isEnabled == true)
        #expect(row?.action == #selector(VerifyThisMacTarget.choose(_:)))
        #expect(target != nil)
        #expect(row.map { Self.plain($0.title) } == "Some people may not see this message")
        #expect(verifies == 1)
    }

    /// Each reason has its sentence and its fix under it, the row is not clickable, and VoiceOver hears both.
    @Test func eachReasonSaysWhoAndWhatTheUserCanDo() {
        // Arrange
        let people = [
            Self.person("bob", .unsignedDevices(1)), Self.person("bea", .unsignedDevices(2)), Self.person("carol", .noVerification),
            Self.person("dave", .unverifiedPerson), Self.person("erin", .unreachable(1)), Self.person("finn", .serverUnreachable),
            Self.person("gus", .devicesPending),
        ]

        // Act
        let rows = MessageMenuReceipts.rows(of: Array(people.prefix(5))) + MessageMenuReceipts.rows(of: Array(people.dropFirst(5)))

        // Assert
        #expect(
            rows.map { Self.plain($0.title) } == [
                "bob can't read this on a device they haven't verified", "bea can't read this on 2 devices they haven't verified",
                "carol can't read this: their app doesn't use verification", "dave can't read this: you share only with people you've verified",
                "erin can't read this on one of their devices yet", "finn can't read this yet: their server didn't answer",
                "gus can't read this yet: Fabric is still getting their devices",
            ])
        #expect(
            rows.map(\.subtitle) == [
                "Ask them to verify their devices. Your next messages will reach them.", "Ask them to verify their devices. Your next messages will reach them.",
                "To share with them, choose Also people who don't verify in this conversation's details.", "Verify them to share your next messages with them.",
                "Fabric couldn't set up a secure connection to them yet, and sends the key as soon as it can.",
                "Fabric sends the key when their server answers.", "Fabric sends the key as soon as their devices arrive.",
            ])
        #expect(rows.allSatisfy { !$0.isEnabled && $0.action == nil })
        #expect(rows.allSatisfy { ($0.accessibilityLabel() ?? "").hasSuffix($0.subtitle ?? "-") })
    }

    /// At most five people are named, a person with two reasons counting once, and the others are counted in one row.
    @Test func fivePeopleAreNamedAndTheOthersCounted() {
        // Arrange
        let named = ["a", "b", "c", "d", "e"].map { Self.person($0, .unsignedDevices(1)) }
        let twice = Self.person("a", .unreachable(1))

        // Act
        let one = MessageMenuReceipts.rows(of: named + [twice, Self.person("f", .unsignedDevices(1))])
        let two = MessageMenuReceipts.rows(of: named + [Self.person("f", .noVerification), Self.person("g", .unverifiedPerson)])

        // Assert
        #expect(one.count == 7)
        #expect(one.last?.title == "1 more person can't read this on some of their devices")
        #expect(two.count == 6)
        #expect(two.last?.title == "2 more people can't read this on some of their devices")
    }

    /// The rows go under the delivery row of the account's message, above Seen by, once; no one unable to read it adds
    /// nothing.
    @Test func theRowsGoUnderTheDeliveryRowOnce() throws {
        // Arrange
        let menu = NSMenu()
        let section = try #require(MessageMenuReceipts.append(to: menu, item: try Self.ownMessage(), times: .current, today: .unknown))
        let quiet = NSMenu()
        let quietSection = try #require(MessageMenuReceipts.append(to: quiet, item: try Self.ownMessage(), times: .current, today: .unknown))
        let before = quiet.items.count

        // Act
        section.showUnreadable([Self.person("bob", .unsignedDevices(1))])
        section.showUnreadable([Self.person("bob", .unsignedDevices(1))])
        quietSection.showUnreadable([])

        // Assert
        let delivery = try #require(section.delivery)
        let index = try #require(menu.items.firstIndex(of: delivery))
        #expect(Self.plain(menu.items[index + 1].title) == "bob can't read this on a device they haven't verified")
        #expect(section.unreadable.count == 1)
        #expect(menu.items.firstIndex { $0 === section.seenBy } == index + 2)
        #expect(quiet.items.count == before)
    }
}
