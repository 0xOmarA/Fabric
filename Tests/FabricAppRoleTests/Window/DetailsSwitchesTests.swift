import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// The parts the details' switches and watch act through, on their own: the receipt type a read gets, the typing
/// notifications a room sends, and the commits the open details read again on.
@MainActor
@Suite
struct DetailsSwitchesTests {
    /// The room of these tests.
    nonisolated static let room = try! RoomId("!switches:fabric.test")
    /// Another room.
    nonisolated static let other = try! RoomId("!other:fabric.test")
    /// The account.
    nonisolated static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A read in a room whose Send Read Receipts is off is private even when the account sends public receipts; one whose
    /// switch is on is public even when the account sends private ones; a room never turned follows the account.
    @Test func receiptTypeFollowsTheConversationsSwitchBeforeTheAccount() async {
        // Arrange
        let preferences = ConversationPreferences.memory()
        preferences.set(.readReceipts, of: Self.room, account: Self.account, to: false)
        preferences.set(.readReceipts, of: Self.other, account: Self.account, to: true)
        let untouched = try! RoomId("!untouched:fabric.test")

        // Act
        let off = await InboxReceipts.receiptKind(in: Self.room, of: Self.account, conversations: preferences) { .read }
        let on = await InboxReceipts.receiptKind(in: Self.other, of: Self.account, conversations: preferences) { .readPrivate }
        let followsPublic = await InboxReceipts.receiptKind(in: untouched, of: Self.account, conversations: preferences) { .read }
        let followsPrivate = await InboxReceipts.receiptKind(in: untouched, of: Self.account, conversations: preferences) { .readPrivate }

        // Assert
        #expect(off == .readPrivate)
        #expect(on == .read)
        #expect(followsPublic == .read)
        #expect(followsPrivate == .readPrivate)
    }

    /// A room that sends no typing notifications (its Send Read Receipts off) records none, while another room's typing
    /// is recorded.
    @Test func typingIsDroppedInARoomThatSendsNoReceipts() async throws {
        // Arrange
        let inbox = HeldInbox()
        inbox.latch.open()
        let capabilities = LiveCapabilities(AccountCapabilities(access: .member, versions: .known(SupportedVersions(versions: ["v1.17"]))))
        let composing = ComposingCommands(commands: inbox, capabilities: capabilities, time: ManualTimeSource().timeSource)
        composing.sendsTyping = { $0 != Self.room }

        // Act
        composing.deliver(.typing(.typing), in: Self.room)
        composing.deliver(.typing(.typing), in: Self.other)
        await composing.recorded()

        // Assert
        #expect(inbox.kinds == [SetTypingCommand.kind])
        #expect(composing.announcedRooms == [Self.other])
    }

    /// The open details read again for a change of their room's state, membership, tags or summary, and for the push
    /// rules, the receipt choice or the account data at the account's scope; not for another room's changes, nor for a
    /// commit that changed nothing they show (bookkeeping, or the room's timeline alone).
    @Test func detailsReadAgainOnlyForCommitsThatConcernThem() {
        // Arrange
        let changes: [(String, DirtySet)] = [
            ("state here", DirtySet([.roomState: [.room(Self.room)]])),
            ("members here", DirtySet([.membership: [.room(Self.room)]])),
            ("tags here", DirtySet([.accountData: [.room(Self.room)]])),
            ("push rules", DirtySet([.pushRules: [.account]])),
            ("receipt choice", DirtySet([.notificationLedger: [.account]])),
            ("state elsewhere", DirtySet([.roomState: [.room(Self.other)]])),
            ("timeline here", DirtySet([.timeline: [.room(Self.room)]])),
            ("bookkeeping", DirtySet()),
        ]

        // Act
        let concerned = changes.filter { DetailsWatch.concerns([$0.1], room: Self.room) }.map(\.0)
        let together = DetailsWatch.concerns([DirtySet([.timeline: [.room(Self.room)]]), DirtySet([.roomState: [.room(Self.room)]])], room: Self.room)

        // Assert
        #expect(concerned == ["state here", "members here", "tags here", "push rules", "receipt choice"])
        #expect(together)
    }
}
