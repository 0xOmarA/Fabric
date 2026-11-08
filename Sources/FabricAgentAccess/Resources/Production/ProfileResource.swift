internal import FabricJSON

/// `fabric://account/{account}/profile` (agent access 9): `get_my_profile`'s output, listed per granted account.
enum ProfileResource: AccessResource {
    /// The template.
    static let template: StaticString = "fabric://account/{account}/profile"
    /// The title.
    static let title: StaticString = "Profile"
    /// `get_my_profile`'s JSON.
    static let mimeType = ResourceMIMEType.json
    /// Listed per granted account.
    static let listing = ResourceListingRule.listedPerAccount
    /// A display name change.
    static let changedBy: [EventKindName] = [DisplayNameChangedEvent.name]
    /// `get_my_profile` for the account.
    static let read = ResourceRead.mirroring(GetMyProfile.self) { values in ["account": .string(values["account"] ?? "")] }
}
