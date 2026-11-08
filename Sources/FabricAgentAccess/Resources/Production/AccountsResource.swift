internal import FabricJSON

/// `fabric://accounts` (agent access 9): `list_accounts`' output, listed once.
enum AccountsResource: AccessResource {
    /// The template.
    static let template: StaticString = "fabric://accounts"
    /// The title.
    static let title: StaticString = "Accounts"
    /// `list_accounts`' JSON.
    static let mimeType = ResourceMIMEType.json
    /// Listed once.
    static let listing = ResourceListingRule.listedOnce
    /// Grants change it, and they are no event kind.
    static let changedBy: [EventKindName] = []
    /// `list_accounts` with no arguments.
    static let read = ResourceRead.mirroring(ListAccounts.self) { _ in [:] }
}
