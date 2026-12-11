package import FabricCore
package import FabricStore

/// The `x-fabric-open` URL a notification carries in `userInfo["x-fabric-open"]` and the headless role's relay
/// hands to the UI (PN 1.8.6, 1.8.7): store nids and digests only, so no Matrix identifier reaches the OS
/// notification database or the activation table.
///
/// Format `x-fabric-open://n?v=1&k=<kind>&a=<AccountKey>[&r=<room nid>][&e=<event nid>][&t=<thread root nid>]
/// [&d=<alert digest>][&s=<message store tag>]`, with exactly the parameters its kind needs, in that order. Agent access's notices (agent
/// access 4.4, 4.7; CR-W14-29) add three kinds that name no Matrix identifier either: `agentRequest` with the request
/// code and the notice's activation token (`c`, `o`), `agentStep` with the step id and its activation token (`s`, `o`),
/// and `agentOperation` with the account and the operation's command (`a`, `c`); only a token the app verifies opens a
/// sheet, so a URL from anywhere else only selects the row in Settings > Agents. A ring's Answer and a missed call's Call
/// Back, which act rather than open, are the kinds `answer` (`a`, `r`, `e`, the ring's call) and `callBack` with
/// `x=1` (`a`, `r`, `x`), so the window answers the call or places the call instead of only opening the room. Decoding is strict: an unknown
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
    /// Opens an invitation's conversation in Home.
    case invitation(AccountKey, RoomNid)
    /// The fix for a health notice of this scope.
    case healthFix(HealthScope)
    /// An agent-access notice's sheet (agent access 4.4, 4.7).
    case agentAccess(AgentAccessActivation)
    /// A ring's Answer or a missed call's Call Back: the call notification's destination with what its button does.
    case callAction(NotificationDestination, NotificationCallAction)
}

/// What a call notification's button does, beyond opening its room (PN 1.8.7).
package enum NotificationCallAction: Sendable, Equatable {
    /// Answer: the ring's call is answered.
    case answer
    /// Call Back: a call is placed in the missed call's room.
    case callBack
}

/// Where an agent-access notice's click goes (agent access 4.4 steps 3 and 4, 4.7; CR-W14-29): the approval sheet of a
/// request, the step sheet of a step, or the sheet an operation's needs-user destination names. The tokens are the
/// notices' 16 random activation bytes; the app opens the sheet only when the token matches what the agent stored.
package enum AgentAccessActivation: Sendable, Equatable {
    /// `fab1.a.request`: the request `code` (`K7Q-42F`) with the notice's activation `token`.
    case request(code: ActivationRequestCode, token: ActivationBytes)
    /// `fab1.a.step`: the step `step` (16 bytes) with its activation `token`.
    case step(step: ActivationBytes, token: ActivationBytes)
    /// `fab1.a.attention`: the operation `command` of `account`.
    case operation(account: AccountKey, command: CommandID)
}

/// Sixteen bytes an activation URL carries in hex: a notice's activation token or a step id (agent access 4.4).
package struct ActivationBytes: Sendable, Hashable {
    /// Exactly 16 bytes.
    package let bytes: [UInt8]

    /// Wraps 16 bytes; any other count is refused.
    package init?(bytes: [UInt8]) {
        guard bytes.count == 16 else {
            return nil
        }
        self.bytes = bytes
    }

    /// The 32 lower-case hex digits.
    var hex: String {
        String(decoding: bytes.flatMap { [Self.digits[Int($0 >> 4)], Self.digits[Int($0 & 0x0F)]] }, as: UTF8.self)
    }

    /// The lower-case hex digits.
    private static let digits = Array("0123456789abcdef".utf8)

    /// Decodes 32 lower-case hex digits; anything else is `malformed`.
    init(hex: String) throws(ActivationURLError) {
        let values = hex.utf8.map { digit in Self.digits.firstIndex(of: digit) }
        var bytes: [UInt8] = []
        var high: Int?
        for value in values {
            guard let value else {
                throw .malformed
            }
            if let first = high {
                bytes.append(UInt8(truncatingIfNeeded: first << 4 | value))
                high = nil
            } else {
                high = value
            }
        }
        guard high == nil, let token = ActivationBytes(bytes: bytes) else {
            throw .malformed
        }
        self = token
    }
}

/// A request code as an activation URL carries it (agent access 4.4): upper-case letters, digits and hyphens, 1 to
/// 16 of them, so it needs no escaping.
package struct ActivationRequestCode: Sendable, Hashable {
    /// The code's text.
    package let text: String

    /// Validates a code.
    package init?(_ text: String) {
        let bytes = Array(text.utf8)
        let allowed = bytes.allSatisfy { byte in
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
        }
        guard (1...16).contains(bytes.count), allowed else {
            return nil
        }
        self.text = text
    }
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
        case .agentAccess(.request(let code, let token)):
            parameters = [Parameter(name: "k", value: "agentRequest"), Parameter(name: "c", value: code.text), Parameter(name: "o", value: token.hex)]
        case .agentAccess(.step(let step, let token)):
            parameters = [Parameter(name: "k", value: "agentStep"), Parameter(name: "s", value: step.hex), Parameter(name: "o", value: token.hex)]
        case .agentAccess(.operation(let account, let command)):
            parameters = [Parameter(name: "k", value: "agentOperation"), Parameter(name: "a", value: account.rawValue), Parameter(name: "c", value: command.description)]
        case .invitation(let account, let room):
            parameters = [Parameter(name: "k", value: "invite"), Parameter(name: "a", value: account.rawValue), Self.room(room)]
        case .callAction(let destination, let action):
            let account = Parameter(name: "a", value: destination.account.rawValue)
            switch (destination.target, action) {
            case (.call(let room, let invite), _):
                parameters = [Parameter(name: "k", value: "answer"), account, Self.room(room), Self.event("e", invite)]
            case (.callBack(let room), _):
                parameters = [Parameter(name: "k", value: "callBack"), account, Self.room(room), Parameter(name: "x", value: "1")]
            case (.account, _), (.room, _), (.event, _), (.verification, _):
                // Only a ring answers and only a missed call calls back: any other target opens as its notification does.
                parameters = ActivationFields(.notification(destination)).parameters
            }
        case .notification(let destination):
            let account = Parameter(name: "a", value: destination.account.rawValue)
            switch destination.target {
            case .account:
                parameters = [Parameter(name: "k", value: "account"), account]
            case .room(let room):
                parameters = [Parameter(name: "k", value: "room"), account, Self.room(room)]
            case .event(let room, let event, let thread):
                var fields = [Parameter(name: "k", value: "event"), account, Self.room(room), Self.event("e", event)]
                if let thread { fields.append(Self.event("t", thread)) }
                if let storeTag = destination.storeTag { fields.append(Parameter(name: "s", value: storeTag.rawValue)) }
                parameters = fields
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
        switch kind {
        case "agentRequest":
            guard let code = ActivationRequestCode(try required("c", parameters)) else {
                throw .malformed
            }
            return .agentAccess(.request(code: code, token: try ActivationBytes(hex: try required("o", parameters))))
        case "agentStep":
            return .agentAccess(.step(step: try ActivationBytes(hex: try required("s", parameters)), token: try ActivationBytes(hex: try required("o", parameters))))
        case "agentOperation":
            let command = try ActivationBytes(hex: try required("c", parameters))
            guard let id = try? CommandID(bytes: command.bytes) else {
                throw .malformed
            }
            return .agentAccess(.operation(account: try account(try required("a", parameters)), command: id))
        default:
            break
        }
        let destination = try account(try required("a", parameters))
        let target: DestinationTarget
        switch kind {
        case "account": target = .account
        case "room": target = .room(try room(parameters))
        case "invite": return .invitation(destination, try room(parameters))
        case "event":
            let tag: StoreTag?
            do {
                tag = try parameters["s"].map { try StoreTag($0) }
            } catch {
                throw .malformed
            }
            let eventTarget = DestinationTarget.event(
                room: try room(parameters), event: try event("e", parameters),
                threadRoot: try parameters["t"].map { value throws(ActivationURLError) in try eventNid(value) })
            return .notification(NotificationDestination(account: destination, target: eventTarget, storeTag: tag))
        case "call": target = .call(room: try room(parameters), invite: try event("e", parameters))
        case "answer":
            return .callAction(NotificationDestination(account: destination, target: .call(room: try room(parameters), invite: try event("e", parameters))), .answer)
        case "callBack":
            target = .callBack(room: try room(parameters))
            if let acting = parameters["x"] {
                guard acting == "1" else {
                    throw .malformed
                }
                return .callAction(NotificationDestination(account: destination, target: target), .callBack)
            }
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
