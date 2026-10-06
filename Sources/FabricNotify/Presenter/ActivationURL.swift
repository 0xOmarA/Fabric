internal import FabricCore
internal import FabricStore

/// The `x-fabric-open` URL a notification carries in `userInfo["x-fabric-open"]` and the headless role's relay
/// hands to the UI (PN 1.8.6, 1.8.7): store nids and digests only, so no Matrix identifier reaches the OS
/// notification database or the activation table.
///
/// Format `x-fabric-open://n?v=1&k=<kind>&a=<AccountKey>[&r=<room nid>][&e=<event nid>][&t=<thread root nid>]
/// [&d=<alert digest>]`, with exactly the parameters its kind needs, in that order. Decoding is strict: an unknown
/// version, kind or parameter, a repeated or missing parameter, or a nid that is not a positive integer throws,
/// so a stale or forged URL never opens a default place. The codec lives beside the presenter, which writes it, so
/// both the poster and the runtime's router and relay use one definition (change record, see `designChanges`).
///
/// ```swift
/// let url = ActivationURL(.notification(request.destination))
/// let back = try ActivationURL(parsing: url.text)
/// ```
package struct ActivationURL: Sendable, Equatable {
    /// The scheme.
    package static let scheme = "x-fabric-open"
    /// The format version written by this build.
    static let version = "1"

    /// Where the click goes.
    package let destination: ActivationDestination

    /// The URL of `destination`.
    package init(_ destination: ActivationDestination) {
        self.destination = destination
    }

    /// The URL text.
    package var text: String {
        let fields = ActivationFields(destination)
        let query = fields.parameters.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
        return "\(Self.scheme)://n?v=\(Self.version)&\(query)"
    }

    /// Decodes URL text.
    package init(parsing text: String) throws(ActivationURLError) {
        let prefix = "\(Self.scheme)://n?"
        guard text.hasPrefix(prefix) else {
            throw .malformed
        }
        var parameters: [String: String] = [:]
        var order: [String] = []
        for pair in text.dropFirst(prefix.count).split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty, parameters[parts[0]] == nil else {
                throw .malformed
            }
            parameters[parts[0]] = parts[1]
            order.append(parts[0])
        }
        guard parameters["v"] == Self.version else {
            throw .unsupportedVersion
        }
        destination = try ActivationFields.destination(parameters)
        guard ActivationFields(destination).parameters.map(\.name) == Array(order.dropFirst()), order.first == "v" else {
            throw .malformed
        }
    }
}

/// Where an activation opens.
package enum ActivationDestination: Sendable, Equatable {
    /// The destination of a ledger notification.
    case notification(NotificationDestination)
    /// The fix for a health notice of this scope.
    case healthFix(HealthScope)
}

/// The URL parameters of a destination, and their decoding.
private struct ActivationFields {
    /// One parameter.
    struct Parameter {
        /// Its name.
        let name: String
        /// Its value.
        let value: String
    }

    /// The parameters after `v`, in their fixed order.
    let parameters: [Parameter]

    /// The parameters of `destination`.
    init(_ destination: ActivationDestination) {
        switch destination {
        case .healthFix(.agent):
            parameters = [Parameter(name: "k", value: "health")]
        case .healthFix(.account(let key)):
            parameters = [Parameter(name: "k", value: "health"), Parameter(name: "a", value: key.rawValue)]
        case .notification(let destination):
            let account = Parameter(name: "a", value: destination.account.rawValue)
            switch destination.target {
            case .account:
                parameters = [Parameter(name: "k", value: "account"), account]
            case .room(let room):
                parameters = [Parameter(name: "k", value: "room"), account, Self.room(room)]
            case .event(let room, let event, let thread):
                parameters =
                    [Parameter(name: "k", value: "event"), account, Self.room(room), Self.event("e", event)] + (thread.map { [Self.event("t", $0)] } ?? [])
            case .call(let room, let invite):
                parameters = [Parameter(name: "k", value: "call"), account, Self.room(room), Self.event("e", invite)]
            case .callBack(let room):
                parameters = [Parameter(name: "k", value: "callBack"), account, Self.room(room)]
            case .verification(let digest):
                parameters = [Parameter(name: "k", value: "verification"), account, Parameter(name: "d", value: digest.hex)]
            }
        }
    }

    /// The room parameter.
    private static func room(_ room: RoomNid) -> Parameter {
        Parameter(name: "r", value: String(room.value))
    }

    /// An event parameter.
    private static func event(_ name: String, _ event: EventNid) -> Parameter {
        Parameter(name: name, value: String(event.value))
    }

    /// Decodes the destination the parameters name; the caller then checks that exactly its parameters were given.
    static func destination(_ parameters: [String: String]) throws(ActivationURLError) -> ActivationDestination {
        let kind = try required("k", parameters)
        if kind == "health" {
            guard let key = parameters["a"] else {
                return .healthFix(.agent)
            }
            return .healthFix(.account(try account(key)))
        }
        let destination = try account(try required("a", parameters))
        let target: DestinationTarget
        switch kind {
        case "account": target = .account
        case "room": target = .room(try room(parameters))
        case "event":
            target = .event(room: try room(parameters), event: try event("e", parameters), threadRoot: try parameters["t"].map { value throws(ActivationURLError) in try eventNid(value) })
        case "call": target = .call(room: try room(parameters), invite: try event("e", parameters))
        case "callBack": target = .callBack(room: try room(parameters))
        case "verification":
            do {
                target = .verification(try AlertKeyDigest(hex: try required("d", parameters)))
            } catch {
                throw .malformed
            }
        default: throw .unknownKind
        }
        return .notification(NotificationDestination(account: destination, target: target))
    }

    /// A parameter that must be present.
    private static func required(_ name: String, _ parameters: [String: String]) throws(ActivationURLError) -> String {
        guard let value = parameters[name] else {
            throw .malformed
        }
        return value
    }

    /// The account key.
    private static func account(_ text: String) throws(ActivationURLError) -> AccountKey {
        do {
            return try AccountKey(text)
        } catch {
            throw .malformed
        }
    }

    /// The room nid of `r`.
    private static func room(_ parameters: [String: String]) throws(ActivationURLError) -> RoomNid {
        guard let value = Int64(try required("r", parameters)), let room = try? RoomNid(value) else {
            throw .malformed
        }
        return room
    }

    /// The event nid of a parameter.
    private static func event(_ name: String, _ parameters: [String: String]) throws(ActivationURLError) -> EventNid {
        try eventNid(try required(name, parameters))
    }

    /// An event nid from its text.
    private static func eventNid(_ text: String) throws(ActivationURLError) -> EventNid {
        guard let value = Int64(text), let event = try? EventNid(value) else {
            throw .malformed
        }
        return event
    }
}

/// Why an activation URL did not decode.
package enum ActivationURLError: Error, Sendable, Equatable {
    /// Not of the format: wrong scheme, a missing, repeated, extra or misordered parameter, or a bad value.
    case malformed
    /// Another format version.
    case unsupportedVersion
    /// A kind this build does not know.
    case unknownKind
}
