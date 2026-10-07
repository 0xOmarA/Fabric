package import FabricCore
package import FabricNotify

/// What a center's presenters read on every reconciler pass: the delivered notifications and the permission, without
/// the journal's history of adds and removals that `CenterState` keeps for test assertions.
///
/// A presenter reads it through `SharedNotificationCenter.listing()`, which folds only the journal entries appended
/// since its last read: a catch-up that adds 30,000 notifications must not make every pass re-read and re-decode
/// the whole journal, whose transient allocations alone took the agent host far past its footprint budget
/// (backbone 9.1, BB-A22). The production presenter has no such cost; this keeps the double's close to it.
package struct CenterListing: Sendable, Equatable {
    /// The delivered notifications, in the order they were added (a re-add after a removal counts as new).
    package let delivered: [ListedNotification]
    /// The permission.
    package let authorization: PresenterAuthorization
}

/// One delivered notification as a presenter lists it.
package struct ListedNotification: Sendable, Equatable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// The marker the add carried.
    package let marker: NotificationMarker
    /// The adding build.
    package let build: BuildStamp
}

/// The incremental fold behind `CenterListing`: adds replace by identifier, removals and dismissals take identifiers
/// out, and the permission is the last one set (initially `authorized`), as in `CenterState`.
struct ListingFold: Sendable {
    /// The delivered notifications by identifier, with the position of their add.
    private var delivered: [NotificationIdentifier: ListedSlot] = [:]
    /// The position the next new add takes.
    private var nextPosition = 0
    /// One stored copy of each build seen, so thousands of adds of one build share one byte array.
    private var builds: Set<BuildStamp> = []
    /// The permission.
    private var authorization = PresenterAuthorization.authorized

    /// An empty fold.
    init() {}

    /// Folds one more entry.
    mutating func apply(_ entry: CenterEntry) {
        switch entry {
        case .add(let request, let build, _):
            let stored = builds.insert(build).memberAfterInsert
            let position: Int
            if let existing = delivered[request.identifier] {
                position = existing.position
            } else {
                position = nextPosition
                nextPosition += 1
            }
            delivered[request.identifier] = ListedSlot(position: position, marker: request.marker, build: stored)
        case .remove(let identifiers, _):
            identifiers.forEach { delivered[$0] = nil }
        case .dismiss(let identifier):
            delivered[identifier] = nil
        case .authorization(let value):
            authorization = value
        case .request:
            break
        }
    }

    /// The listing now.
    var listing: CenterListing {
        let ordered = delivered.sorted { $0.value.position < $1.value.position }
        return CenterListing(
            delivered: ordered.map { ListedNotification(identifier: $0.key, marker: $0.value.marker, build: $0.value.build) },
            authorization: authorization)
    }
}

/// One delivered notification inside the fold.
private struct ListedSlot: Sendable {
    /// The order of its add among the fold's adds.
    let position: Int
    /// The marker the add carried.
    let marker: NotificationMarker
    /// The adding build.
    let build: BuildStamp
}
