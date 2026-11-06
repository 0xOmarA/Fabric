package import FabricCore

/// The ignore list as a refusal (agent access 4.10, 10.2): a tool that would contact or act on a person the user ignores
/// answers `person_blocked` before it plans anything, from the same `m.ignored_user_list` the hub drops arrivals by.
package enum PersonBlocking {
    /// Throws `person_blocked` when `account` ignores `person`.
    package static func check(_ person: UserId, on account: AccountKey, ignored: any IgnoredSenders) async throws(ToolError) {
        if await ignored.ignored(on: account).contains(person) {
            throw .personBlocked
        }
    }
}
