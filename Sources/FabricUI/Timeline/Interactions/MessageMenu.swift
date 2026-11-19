package import AppKit
internal import FabricPresentation
internal import FabricStrings

/// The message menu (DESIGN.md C65, Slack's More actions menu, `message-actions/015`): the row's actions in groups in
/// Slack's order and Slack's sentence case, each with its symbol and Slack's single-key shortcut, "Delete message…"
/// last in `destructive` red. Slack's groups where Fabric shares them: Edit message first; then, in the place of
/// Slack's own group (Mark unread, Add to saved, reminders), the message's Matrix actions (Add reaction…, Reply in
/// thread, Reply, Forward message…); Copy link and Copy message; Pin to conversation; View source in the place of
/// Slack's Connect to apps; Delete message… alone at the bottom. It is what More in the hover bar, a secondary click on
/// a row and the thread card's ⋯ open, drawn as Slack's menu card (`MenuCard`). Actions the row does not offer are
/// absent. Its last section, the message's delivery and who has seen it, is `MessageMenuReceipts`'.
nonisolated package enum MessageMenu {
    /// One item of the menu.
    package struct Entry: Sendable, Equatable {
        /// The action.
        package let action: TimelineRowAction
        /// The title.
        package let title: String
        /// The leading symbol.
        package let symbol: SymbolName
        /// The key equivalent and its modifiers, shown trailing.
        package let key: String
        /// The key equivalent's modifiers.
        package let modifiers: NSEvent.ModifierFlags
        /// Whether the item is destructive.
        package let destructive: Bool
    }

    /// The groups of `actions`, in the menu's order; empty groups are left out.
    package static func groups(of actions: [TimelineRowAction]) -> [[Entry]] {
        let order: [[TimelineRowAction]] = [
            [.showMessage, .openEncryptionSettings], [.edit], [.react, .viewReactions, .replyInThread, .reply, .forward], [.openInMaps, .saveToFile], [.copyLink, .copy], [.pin, .unpin], [.pollDetails, .endPoll],
