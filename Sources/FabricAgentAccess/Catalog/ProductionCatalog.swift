extension AccessCatalog {
    /// Listing order is shared by the app, the host fixtures and the published catalog digest.
    package static let productionEntries: [AccessCatalogEntry] = [
        .tool(CancelOperation.self),
        .tool(GetConversation.self),
        .tool(GetMessage.self),
        .tool(GetMyProfile.self),
        .tool(GetOperation.self),
        .tool(JoinConversation.self),
        .tool(ListAccounts.self),
        .tool(ListConversations.self),
        .tool(MessagePerson.self),
        .tool(ReadMessages.self),
        .tool(RenameConversation.self),
        .tool(RespondToInvite.self),
        .tool(SearchPeople.self),
        .tool(SearchPublicRooms.self),
        .tool(SendMessage.self),
        .tool(SetDisplayName.self),
        .tool(WaitForEvents.self),
        .eventKind(ConversationRenamedEvent.self),
        .eventKind(DisplayNameChangedEvent.self),
        .eventKind(InviteEvent.self),
        .eventKind(MembershipChangedEvent.self),
        .eventKind(MentionEvent.self),
        .eventKind(MessageEvent.self),
        .eventKind(MessagesMissingEvent.self),
        .eventKind(NewDirectChatEvent.self),
        .resource(AccountsResource.self),
        .resource(ConversationResource.self),
        .resource(ConversationsResource.self),
        .resource(EventsResource.self),
        .resource(MediaResource.self),
        .resource(ProfileResource.self),
    ]

    package static func production() throws(CatalogFailure) -> AccessCatalog {
        try AccessCatalog(entries: productionEntries)
    }
}
