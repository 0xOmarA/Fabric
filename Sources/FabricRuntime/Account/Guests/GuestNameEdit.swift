internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricJSON

/// The name typed on the guest page as the guest's first `edge.profileEdit` intent (EI 1.36, ES 1.4.7): `set` of
/// `displayname`, the one profile field the module lists. The one file that takes the typed name out of its wrapper to
/// put it into that intent's payload (scripts/reveal-allowlist.txt).
enum GuestNameEdit {
    /// The profile edit of `name`.
    static func operation(_ name: UserText) -> ProfileEditOperation {
        .set(field: ProfileFieldName.displayName, value: .string(name.revealForDisplay()))
    }
}
