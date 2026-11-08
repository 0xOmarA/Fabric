/// A read about one event of a room repository's room.
package enum RoomEventRead<Value: Sendable>: Sendable {
    /// The store holds the event in the room: what was read.
    case inRoom(Value)
    /// The store holds no such event in this room.
    case notInRoom
}

extension RoomEventRead: Equatable where Value: Equatable {}
