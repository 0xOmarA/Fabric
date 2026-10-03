/// A repository whose lookup hides absence in an Optional.
package struct Rooms {
    /// Finds a room.
    package func find(
        id: Int
    ) throws(StoreFailure) -> Room? { nil }
}
