/// The same offered first-conversation actions in the two measured C38 placements.
@MainActor
package enum SidebarNewAccountState {
    /// The full Home list state.
    package static func list(actions: [StateAction], appearance: DesignAppearance) -> ListStateView {
        ListStateView(
            symbol: .bubbleLeftAndBubbleRight, title: "No Conversations", body: "Start one, or find a room to join.",
            actions: actions, appearance: appearance)
    }

    /// The card where a conversation will appear.
    package static func card(actions: [StateAction], appearance: DesignAppearance) -> TextStateView {
        TextStateView(
            title: "No Conversation Selected", body: "Start a conversation, or browse public rooms.",
            actions: actions, appearance: appearance)
    }
}
