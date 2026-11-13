/// Logs what failed.
func failed(_ error: SyncFailure, room: RoomId, url: URL) {
    Log.sync.error("described: \(String(describing: error), privacy: .public)")
    Log.sync.error("reflected: \(String(reflecting: error), privacy: .public)")
    Log.sync.error("own rendering: \(error.description, privacy: .public)")
    Log.sync.error("foundation: \(error.localizedDescription, privacy: .public)")
    Log.sync.error("built: \("room \(room)", privacy: .public)")
    Log.sync.error("two: \(error.name, privacy: .public) then \(url.debugDescription, privacy: .public)")
}
