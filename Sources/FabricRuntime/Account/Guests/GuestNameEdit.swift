internal import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricJSON

/// A display name as an `edge.profileEdit` operation (EI 1.36, ES 1.4.7; agent access 15.13): `set` of `displayname`.
/// The guest page's typed name becomes the guest's first intent through it, and agent access's `set_display_name`
/// builds its `AccountOperationCommand` from it, so both send the edit the account's profile page would. The one file
/// that takes such a name out of its wrapper to put it into the operation's payload (scripts/reveal-allowlist.txt).
///
/// ```swift
/// let command = AccountOperationCommand(GuestNameEdit.operation(name))
/// ```
package enum GuestNameEdit {
    /// The profile edit that sets the display name to `name`.
    package static func operation(_ name: UserText) -> ProfileEditOperation {
        .set(field: ProfileFieldName.displayName, value: .string(name.revealForDisplay()))
    }
}
