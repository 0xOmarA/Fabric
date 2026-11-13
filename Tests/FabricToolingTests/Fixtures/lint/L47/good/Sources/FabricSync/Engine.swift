/// Logs what failed.
func failed(_ error: SyncFailure, room: RoomId, count: Int) {
    Log.sync.error("shape: \(cases: error)")
    Log.sync.error("name: \(error.name, privacy: .public), \(count, privacy: .public) rooms")
    Log.sync.error("private: \(String(describing: error), privacy: .private) in \(room, privacy: .private(mask: .hash))")
    // Log.sync.error("commented out: \(String(describing: error), privacy: .public)")
    Log.sync.error("descriptor: \(error.descriptionKind, privacy: .public)")
}
