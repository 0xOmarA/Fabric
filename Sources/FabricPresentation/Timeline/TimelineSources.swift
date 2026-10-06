package import FabricCore
package import FabricStore
package import FabricSync

/// Where a timeline asks DC for history (DC 7.4): the account's `PaginationController`. Views express demand
/// through the model and never call the network from layout (timeline mode 6); one request per direction is in
/// flight at a time, and an offline request waits at the coordinator's gate, so an offline scroll issues none
/// (C75).
nonisolated package protocol PaginationRequesting: Sendable {
    /// Runs `demand` and reports how it ended; the pages themselves arrive as commits.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult
}

/// The account's pagination controller serves timelines.
extension PaginationController: PaginationRequesting {}

/// Where a timeline reads the room's outgoing items (DC 7.7, 12.3): this process's submissions, unimported inbox
/// rows and the store's `outgoing` rows, merged by transaction (`OutgoingRepository`).
nonisolated package protocol EchoSource: Sendable {
    /// The outgoing items of `room`, in display order.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem]
}

/// The account's outgoing repository serves timelines.
extension OutgoingRepository: EchoSource {
    /// Every outgoing item of `room`.
    nonisolated package func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        try await items(in: room)
    }
}
