import AppKit
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricSync
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// Who reacted (DESIGN.md C49, Slack's who-reacted tooltip): resting the pointer on a pill names the people who reacted
/// with it, "You" first, three names at most and then how many more, and names the reaction by its Unicode short name; a
/// second line says how to take the account's reaction back or that it cannot be. VoiceOver hears the same sentences in
/// the message's label, and each pill reads "Party Popper, 3, selected".
///
/// Every tooltip is read as the pointer would find it: a real row in a window whose content view is flipped, as the main
/// window's `FieldView` is, hit at the middle of the pill's rectangle by the window's own hit test. No tooltip window
/// opens and no event is sent.
@MainActor
@Suite(.serialized)
struct WhoReactedTests {
    /// The account.
    nonisolated static let me = try! UserId("@me:example.org")
    /// The room's creator.
    nonisolated static let alice = try! UserId("@alice:example.org")
    /// The message.
    nonisolated static let message = try! EventId("$message:example.org")
    /// The table width the row is laid out in.
    nonisolated static let width: CGFloat = 900

    /// A reactor named `name`.
    static func named(_ name: String) -> SenderLabel {
        .named(UserText(name))
    }

    /// The account's confirmed reaction.
    static func own() throws -> OwnReactionMark {
        .reacted(try EventId("$own:example.org"))
    }

    /// The account's rules in a room version 11 room Alice created, `levels` its power levels' content.
    static func capabilities(levels: String = "{}") throws -> RoomCapabilities {
        let rules = KnownRoomVersion.v11.rules
        let creators = try rules.creators(createSender: alice, content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let facts = try rules.powerLevels(from: try JSONDocument.parse(Array(levels.utf8)).root, creators: creators)
        return RoomCapabilities(user: me, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: facts)), membership: .joined, encryption: .unencrypted)
    }

    /// An English row context where the account may react and take its reactions back, or under `room`.
    static func context(room: RowRoomCapabilities? = nil) throws -> TimelineRowContext {
        TimelineRowContext(
            backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), room: try room ?? .read(capabilities()))
    }

    /// Alice's message carrying `reactions`.
    static func item(_ reactions: [ReactionItem]) -> TimelineItem {
        let header = EventHeader(
            event: message, sender: alice, senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: reactions, thread: .none,
            authenticity: .notEncrypted)
        let content = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "launch at noon"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(message)), content: .message(content))
    }

    /// A window whose flipped content view holds a row of `item` at its top, laid out as the table lays it out.
    @MainActor
    final class RowWindow {
        let window: NSWindow
        let row: TimelineRowView
        let handler = PillRestingRowHandler()

        init(_ item: TimelineItem, context: TimelineRowContext) {
            let textWidth = TimelineRowMetrics.textWidth(inTableOf: WhoReactedTests.width)
            let height = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: textWidth)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: WhoReactedTests.width, height: height + 100), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let content = FlippedContent(frame: NSRect(x: 0, y: 0, width: WhoReactedTests.width, height: height + 100))
            window.contentView = content
            row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: WhoReactedTests.width, height: height))
            content.addSubview(row)
            show(item, context: context)
        }

        /// Shows `item` in the same row, as the table does when the page's next read changes it.
        func show(_ item: TimelineItem, context: TimelineRowContext) {
            row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler))
            row.layoutSubtreeIfNeeded()
        }

        /// The pills shown, in order.
        var pills: [ReactionPill] {
            row.pills.subviews.compactMap { $0 as? ReactionPill }.sorted { $0.frame.minX < $1.frame.minX }
        }

        /// The tooltip the pointer finds resting at the middle of the `index`th pill: the one the pill's rectangle answers
        /// there, where the window's own hit test reaches that pill and nothing over it.
        func tooltip(ofPill index: Int) -> String? {
            let frame = row.convert(row.pillFrames[index], to: nil)
            let middle = CGPoint(x: frame.midX, y: frame.midY)
            if case .view(let hit) = window.contentView?.windowHit(at: middle) {
                #expect(hit === pills[index], "the pointer reaches \(type(of: hit)) over the pill")
            } else {
                Issue.record("the window hits nothing over the pill")
            }
            return row.pillToolTip(at: middle).map { WhoReactedTests.withoutIsolates($0) }
        }

        func close() {
            window.close()
        }
    }

    /// `text` without the bidirectional isolates the localised sentence wraps names and the reaction in.
    nonisolated static func withoutIsolates(_ text: String) -> String {
        String(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }.map(Character.init))
    }

    /// Two others' pill names both; the account's pill names "You" first and says how to take it back.
    @Test func whoReactedTooltipNamesTheReactors() throws {
        // Arrange
        let party = ReactionItem(key: "🎉", count: 2, own: .none, reactors: .named([Self.named("Ava Chen"), Self.named("Ben Ortiz")]))
        let fire = ReactionItem(key: "🔥", count: 3, own: try Self.own(), reactors: .named([Self.named("Ava Chen"), Self.named("Ben Ortiz")]))
        let shown = RowWindow(Self.item([party, fire]), context: try Self.context())
        defer { shown.close() }

        // Act
        let tooltips = [shown.tooltip(ofPill: 0), shown.tooltip(ofPill: 1)]

        // Assert
        #expect(
            tooltips == [
                "Ava Chen and Ben Ortiz reacted with Party Popper",
                "You, Ava Chen, and Ben Ortiz reacted with Fire\nClick to remove your reaction",
            ])
    }

    /// A pill names three people at most, "You" counted among them, then how many more reacted, in the singular for one.
    @Test func whoReactedTooltipStopsAtThreeNames() throws {
        // Arrange
        let reactors = ReactorNames.named([Self.named("Ava Chen"), Self.named("Ben Ortiz"), Self.named("Cy Park")])
        let many = ReactionItem(key: "👍", count: 7, own: .none, reactors: reactors)
        let manyWithYou = ReactionItem(key: "👀", count: 7, own: try Self.own(), reactors: reactors)
        let oneMore = ReactionItem(key: "✅", count: 4, own: .none, reactors: reactors)
        let shown = RowWindow(Self.item([many, manyWithYou, oneMore]), context: try Self.context())
        defer { shown.close() }

        // Act
        let tooltips = (0..<3).map { shown.tooltip(ofPill: $0) }

        // Assert
        #expect(
            tooltips == [
                "Ava Chen, Ben Ortiz, Cy Park, and 4 others reacted with Thumbs Up",
                "You, Ava Chen, Ben Ortiz, and 4 others reacted with Eyes\nClick to remove your reaction",
                "Ava Chen, Ben Ortiz, Cy Park, and 1 other reacted with Check Mark Button",
            ])
    }

    /// The reaction is named as C49 names it: an emoji by its short name in title case, matched with or without its
    /// variation selector and with its skin tone; a text key in quotes. The raw key is never shown where a name exists.
    @Test func whoReactedTooltipNamesTheReactionByItsShortName() throws {
        // Arrange
        let ava = ReactorNames.named([Self.named("Ava Chen")])
        let keys = ["❤️", "❤", "👍🏽", "🇨🇦", "+1"]
        let shown = RowWindow(Self.item(keys.map { ReactionItem(key: $0, count: 1, own: .none, reactors: ava) }), context: try Self.context())
        defer { shown.close() }

        // Act
        let tooltips = keys.indices.map { shown.tooltip(ofPill: $0) }

        // Assert
        #expect(
            tooltips == [
                "Ava Chen reacted with Red Heart", "Ava Chen reacted with Red Heart", "Ava Chen reacted with Thumbs Up: Medium Skin Tone",
                "Ava Chen reacted with Flag: Canada", "Ava Chen reacted with “+1”",
            ])
    }

    /// Where the room does not let the account take its reaction back, its pill says so instead of "Click to remove"; a
    /// reaction still sending can always be cancelled; others' pills have no second line; a row read without its
    /// reactors says how many reacted.
    @Test func whoReactedTooltipSaysWhetherTheReactionCanBeTakenBack() throws {
        // Arrange
        let denied = try Self.capabilities(levels: #"{"events":{"m.room.redaction":100}}"#)
        let own = ReactionItem(key: "🎉", count: 2, own: try Self.own(), reactors: .named([Self.named("Ava Chen")]))
        let sending = ReactionItem(key: "👀", count: 1, own: .sending(try TransactionId("txn")), reactors: .named([]))
        let unread = ReactionItem(key: "🔥", count: 3, own: .none)
        let shown = RowWindow(Self.item([own, sending, unread]), context: try Self.context(room: .read(denied)))
        defer { shown.close() }

        // Act
        let tooltips = (0..<3).map { shown.tooltip(ofPill: $0) }

        // Assert
        #expect(
            tooltips == [
                "You and Ava Chen reacted with Party Popper\nYou can't remove your reactions in this conversation.",
                "You reacted with Eyes\nClick to remove your reaction",
                "3 people reacted with Fire",
            ])
    }

    /// The tooltip follows the page's next read while the pill is on screen: a reactor's new name, and a reactor who took
    /// their reaction back.
    @Test func whoReactedTooltipFollowsNamesAndReactors() throws {
        // Arrange
        let before = ReactionItem(key: "🎉", count: 2, own: .none, reactors: .named([Self.named("Ava Chen"), Self.named("Ben Ortiz")]))
        let renamed = ReactionItem(key: "🎉", count: 2, own: .none, reactors: .named([Self.named("Ava Chen"), Self.named("Benjamin")]))
        let removed = ReactionItem(key: "🎉", count: 1, own: .none, reactors: .named([Self.named("Benjamin")]))
        let context = try Self.context()
        let shown = RowWindow(Self.item([before]), context: context)
        defer { shown.close() }

        // Act
        let first = shown.tooltip(ofPill: 0)
        shown.show(Self.item([renamed]), context: context)
        let afterRename = shown.tooltip(ofPill: 0)
        shown.show(Self.item([removed]), context: context)
        let afterRemoval = shown.tooltip(ofPill: 0)

        // Assert
        #expect(first == "Ava Chen and Ben Ortiz reacted with Party Popper")
        #expect(afterRename == "Ava Chen and Benjamin reacted with Party Popper")
        #expect(afterRemoval == "Benjamin reacted with Party Popper")
    }

    /// VoiceOver: the message's label says who reacted with each reaction, separated by semicolons; a pill reads its
    /// name and count, the account's own as selected with the help "Removes your reaction".
    @Test func whoReactedIsPartOfTheMessagesVoiceOverLabel() throws {
        // Arrange
        let heart = ReactionItem(key: "❤️", count: 1, own: .none, reactors: .named([Self.named("Alice")]))
        let thumbs = ReactionItem(key: "👍", count: 3, own: .none)
        let party = ReactionItem(key: "🎉", count: 3, own: try Self.own(), reactors: .named([Self.named("Ava Chen"), Self.named("Ben Ortiz")]))
        let shown = RowWindow(Self.item([heart, thumbs, party]), context: try Self.context())
        defer { shown.close() }

        // Act
        let label = Self.withoutIsolates(shown.row.accessibilityLabel() ?? "")
        let pills = shown.pills.map { pill in
            (label: Self.withoutIsolates(pill.accessibilityLabel() ?? ""), selected: pill.isAccessibilitySelected(), help: pill.accessibilityHelp().map(Self.withoutIsolates))
        }

        // Assert
        #expect(label.hasSuffix("Alice reacted with Red Heart; 3 people reacted with Thumbs Up; You, Ava Chen, and Ben Ortiz reacted with Party Popper"), "\(label)")
        #expect(pills.map(\.label) == ["Red Heart, 1", "Thumbs Up, 3", "Party Popper, 3"])
        #expect(pills.map(\.selected) == [false, false, true])
        #expect(pills.map(\.help) == ["Alice reacted with Red Heart", "3 people reacted with Thumbs Up", "Removes your reaction"])
    }
}

/// A row handler that does nothing: resting on a pill acts on nothing.
final class PillRestingRowHandler: TimelineRowHandling {
    /// Does nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// A content view drawn from the top, as the main window's `FieldView` is.
private final class FlippedContent: NSView {
    override var isFlipped: Bool {
        true
    }
}
