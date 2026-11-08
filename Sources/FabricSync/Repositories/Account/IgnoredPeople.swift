package import FabricCore
package import FabricStore

/// Whether the user ignores a person (agent access 4.10, 10.2): the account's `m.ignored_user_list` as the store holds
/// it, the list the event hub drops arrivals by, so a tool that would contact a person answers `person_blocked` before
/// it plans anything. It reveals nothing about any room.
///
/// ```swift
/// if try await account.read(IgnoredPeople.self).ignores(carol) { throw .personBlocked }
/// ```
package struct IgnoredPeople: AgentReadable {
    /// The account's readers.
    private let readers: ReaderPool

    /// The list over `scope`'s readers.
    package init(scope: AccountReadScope) {
        readers = scope.readers
    }

    /// Whether the user ignores `person`.
    package func ignores(_ person: UserId) async throws(StoreFailure) -> Bool {
        try await readers.read { snapshot throws(StoreFailure) in try IgnoredUsersReading.contains(person, in: snapshot) }.value
    }
}
