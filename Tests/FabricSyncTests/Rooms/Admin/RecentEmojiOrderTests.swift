import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// The picker's two orders with this Mac's own uses joined (`RecentEmojiOrder`, `OwnEmojiUses`): an emoji whose last
/// use stayed on this Mac (text sent into an encrypted conversation) stands just before the first entry this Mac used
/// earlier than it, or last when there is none; the entries other clients put in the synced list keep their places; its
/// uses that stayed here add to its synced total.
struct RecentEmojiOrderTests {
    /// 🦊 typed into an encrypted room, then 🐙 sent as a reaction: this Mac shows 🐙 then 🦊, and the synced list
    /// holds only 🐙.
    @Test func aUseThatStayedRanksAfterThisMacsLaterSyncedUse() throws {
        // Arrange
        let synced = try Self.content([("🐙", 1)])
        let own = [Self.synced("🐙", at: 5), Self.stayed("🦊", at: 3, total: 1)]

        // Act
        let order = RecentEmojiOrder(synced, own: own)

        // Assert
        #expect(order.recent == ["🐙", "🦊"])
        #expect(order.frequent == ["🐙", "🦊"])
    }

    /// A use that stayed, newer than this Mac's last synced use, comes before it; the entry another client put first
    /// keeps its place, since this Mac knows nothing of when it was used.
    @Test func aNewerUseThatStayedGoesBeforeThisMacsOlderUsesOnly() throws {
        // Arrange
        let synced = try Self.content([("🎉", 3), ("🐙", 2)])
        let own = [Self.stayed("🦊", at: 6, total: 4), Self.synced("🐙", at: 5)]

        // Act
        let order = RecentEmojiOrder(synced, own: own)

        // Assert
        #expect(order.recent == ["🎉", "🦊", "🐙"])
        #expect(order.frequent == ["🦊", "🎉", "🐙"])
    }

    /// An emoji of the synced list whose latest use from this Mac stayed here moves to its place by that use, and its
    /// stayed uses add to its synced total.
    @Test func anEmojiOfTheSyncedListMovesByItsLaterUseThatStayed() throws {
        // Arrange
        let synced = try Self.content([("🐙", 2), ("🎉", 3)])
        let own = [Self.stayed("🎉", at: 7, total: 2), Self.synced("🐙", at: 5)]

        // Act
        let order = RecentEmojiOrder(synced, own: own)

        // Assert
        #expect(order.recent == ["🎉", "🐙"])
        #expect(order.frequent == ["🎉", "🐙"])
    }

    /// Without a use that stayed on this Mac the orders are the synced list's alone, whatever this Mac logged.
    @Test func withoutAUseThatStayedTheOrdersAreTheSyncedOnes() throws {
        // Arrange
        let synced = try Self.content([("🎉", 3), ("🐙", 5)])
        let own = [Self.synced("🐙", at: 5)]

        // Act
        let joined = RecentEmojiOrder(synced, own: own)
        let alone = RecentEmojiOrder(synced)

        // Assert
        #expect(joined == alone)
        #expect(joined.frequent == ["🐙", "🎉"])
    }

    /// The synced document of `entries`, each an emoji and its total.
    static func content(_ entries: [(String, Int64)]) throws -> RecentEmojiContent {
        RecentEmojiContent(recentEmoji: try entries.map { emoji, total in FabricProtocol.RecentEmoji(emoji: emoji, total: try RecentEmojiTotal(JSONNumber(total))) })
    }

    /// A use from this Mac at `commit` that went to the synced list.
    static func synced(_ emoji: String, at commit: Int64) -> OwnEmojiUses.Use {
        OwnEmojiUses.Use(emoji: emoji, lastUse: commit, lastStayed: false, stayedTotal: 0)
    }

    /// A use from this Mac at `commit` that stayed here, its `total`-th.
    static func stayed(_ emoji: String, at commit: Int64, total: Int64) -> OwnEmojiUses.Use {
        OwnEmojiUses.Use(emoji: emoji, lastUse: commit, lastStayed: true, stayedTotal: total)
    }
}
