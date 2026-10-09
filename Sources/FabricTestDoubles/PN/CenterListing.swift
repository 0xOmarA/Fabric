package import FabricCore
internal import FabricJSON
package import FabricNotify

/// What a presenter reads from the shared center on every call: the delivered list (identifiers, markers and adding
/// builds, no request content) and the permission.
///
/// `SharedNotificationCenter.listing()` keeps it folded incrementally, reading only the journal lines appended since
/// its last read, because a `FabricHost` presenter lists the center on every reconciler pass and reads the
/// permission on every monitor read: folding the whole journal with every request each time made a test double cost
/// the agent tens of megabytes during a large catch-up (BB-A22 measures the whole process, BB 9.1).
package struct CenterListing: Sendable, Equatable {
    /// The delivered notifications, in the order they were first added since they were last taken out.
    package let delivered: [ListedNotification]
    /// The permission.
    package let authorization: PresenterAuthorization
}

/// One delivered notification as a presenter lists it.
package struct ListedNotification: Sendable, Equatable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// Its marker (a health notice's tag).
    package let marker: NotificationMarker
    /// The build that added it.
    package let build: BuildStamp
}

/// The running fold behind `CenterListing`.
struct ListingFold: Sendable {
    /// The delivered notifications in first-add order.
    private var delivered = OrderedDelivery<ListedNotification>()
    /// The permission (initially `authorized`).
    private var authorization = PresenterAuthorization.authorized
    /// The adding builds seen so far (one or two in practice), so thousands of delivered notifications share one
    /// copy of each build's bytes instead of one decoded per line.
    private var builds: [BuildStamp] = []

    /// An empty center's fold.
    init() {}

    /// Applies one journal entry.
    mutating func apply(_ entry: ListingEntry) {
        switch entry {
        case .add(let notification):
            let build = shared(notification.build)
            delivered.add(
                ListedNotification(identifier: notification.identifier, marker: notification.marker, build: build), for: notification.identifier)
        case .remove(let identifiers):
            delivered.take(identifiers)
        case .authorization(let value):
            authorization = value
        case .unlisted:
            break
        }
    }

    /// The listing now.
    var listing: CenterListing {
        CenterListing(delivered: delivered.values, authorization: authorization)
    }

    /// The identifiers of `identifiers` that are delivered, in their order.
    func delivered(among identifiers: [NotificationIdentifier]) -> [NotificationIdentifier] {
        identifiers.filter { delivered.contains($0) }
    }

    /// The stored copy of `build`, keeping the first one seen.
    private mutating func shared(_ build: BuildStamp) -> BuildStamp {
        if let known = builds.first(where: { $0 == build }) {
            return known
        }
        builds.append(build)
        return build
    }
}

/// Delivered values keyed by identifier, listed in the order each was first added since it was last taken out: a
/// replacement keeps its place, a re-add after a removal goes to the end, and no identifier is listed twice.
///
/// The values are kept in that order as they arrive, so listing them hands out the stored array (shared, not
/// copied) instead of sorting every delivered notification again: a presenter lists on every reconciler pass, and
/// during a large catch-up a pass followed every 64 adds, so sorting and copying thousands of entries per pass was
/// most of what the poster's passes allocated (BB-A22 measures the whole agent process, BB 9.1).
struct OrderedDelivery<Value: Sendable>: Sendable {
    /// The delivered values in first-add order.
    private(set) var values: [Value] = []
    /// The identifier of each value, at the same position.
    private var identifiers: [NotificationIdentifier] = []
    /// Where each identifier's value is in `values`.
    private var positions: [NotificationIdentifier: Int] = [:]

    /// Adds `value`, replacing a delivered one with the same identifier in place.
    mutating func add(_ value: Value, for identifier: NotificationIdentifier) {
        guard let position = positions[identifier] else {
            positions[identifier] = values.count
            values.append(value)
            identifiers.append(identifier)
            return
        }
        values[position] = value
    }

    /// Takes `taken` out, keeping the order of the rest.
    mutating func take(_ taken: [NotificationIdentifier]) {
        let removed = Set(taken.compactMap { positions.removeValue(forKey: $0) })
        guard !removed.isEmpty else {
            return
        }
        let kept = values.indices.filter { !removed.contains($0) }
        values = kept.map { values[$0] }
        identifiers = kept.map { identifiers[$0] }
        for (position, identifier) in identifiers.enumerated() {
            positions[identifier] = position
        }
    }

    /// Whether `identifier` is delivered.
    func contains(_ identifier: NotificationIdentifier) -> Bool {
        positions[identifier] != nil
    }
}

/// A journal entry reduced to what the listing needs.
enum ListingEntry: Sendable {
    /// A notification was added (or replaced).
    case add(ListedNotification)
    /// Identifiers were taken out (by a presenter or the user).
    case remove([NotificationIdentifier])
    /// The permission changed.
    case authorization(PresenterAuthorization)
    /// An entry that changes neither (a permission request).
    case unlisted

    /// The listing's part of `entry`.
    init(_ entry: CenterEntry) {
        switch entry {
        case .add(let request, let build, _):
            self = .add(ListedNotification(identifier: request.identifier, marker: request.marker, build: build))
        case .remove(let identifiers, _):
            self = .remove(identifiers)
        case .dismiss(let identifier):
            self = .remove([identifier])
        case .authorization(let value):
            self = .authorization(value)
        case .request:
            self = .unlisted
        }
    }

    /// Decodes the listing's part of one journal line, without decoding an add's request content.
    init(json: JSONView) throws(CenterJournalError) {
        do {
            switch try json.member("op").string() {
            case "add":
                let request = try json.member("request")
                let marker: NotificationMarker =
                    if let health = request["health"] { .healthNotice(try HealthNoticeTag(encoded: try health.string())) } else { .plain }
                self = .add(
                    ListedNotification(
                        identifier: try Self.identifier(try request.member("identifier")), marker: marker,
                        build: try BuildText.stamp(try json.member("build").string())))
            case "remove":
                self = .remove(try json.member("identifiers").elements().map { view throws(CenterJournalError) in try Self.identifier(view) })
            case "dismiss":
                self = .remove([try Self.identifier(try json.member("identifier"))])
            case "authorization":
                guard let value = PresenterAuthorization(rawValue: try json.member("value").int64()) else {
                    throw CenterJournalError.malformedLine
                }
                self = .authorization(value)
            case "request":
                self = .unlisted
            default:
                throw CenterJournalError.malformedLine
            }
        } catch let error as CenterJournalError {
            throw error
        } catch {
            throw .malformedLine
        }
    }

    /// An identifier from a JSON string.
    private static func identifier(_ view: JSONView) throws(CenterJournalError) -> NotificationIdentifier {
        do {
            return try NotificationIdentifier(try view.string())
        } catch {
            throw .malformedLine
        }
    }
}
