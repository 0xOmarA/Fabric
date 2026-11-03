package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricMCP
internal import FabricStore
internal import Foundation

/// The agent's start epoch (agent access 4.7): 8 random bytes drawn at each agent start, and the instant of the start
/// on the process's continuous clock. A confirmation token or `requestState` carries the epoch and its expiry as an
/// offset from the start, so a token from before the last agent start is refused as expired and the used set never has
/// to survive a restart, and no local instant leaves the process (BB Law 14).
package struct AgentStartEpoch: Sendable, Hashable {
    /// The 8 random bytes.
    package let bytes: [UInt8]
    /// The start, on the process's continuous clock.
    let started: ContinuousClock.Instant

    /// The epoch of a start now, on `time`.
    package init(time: TimeSource) {
        var generator = SystemRandomNumberGenerator()
        bytes = RandomBytes.bytes(count: 8, using: &generator)
        started = time.continuousNow
    }

    /// The time since the start, read on `time`.
    func elapsed(on time: TimeSource) -> Duration {
        started.duration(to: time.continuousNow)
    }
}

/// The confirmations of one agent start (agent access 4.7, 12.2): the start epoch and the used set, which holds at most
/// 1,024 entries and evicts only expired ones; when it holds 1,024 unexpired ones a new confirmation answers `busy`
/// instead of evicting anything. A token is single use: its nonce enters the set when it is first accepted.
package actor ConfirmationLedger {
    /// The most entries the used set holds (12.2).
    package static let capacity = 1_024
    /// How long a confirmation token or `requestState` lives.
    package static let lifetime: Duration = .seconds(300)

    /// The start epoch.
    package nonisolated let epoch: AgentStartEpoch
    /// The clock the expiries run on.
    private let time: TimeSource
    /// The used nonces, each with its expiry as an offset from the start.
    private var used: [[UInt8]: Duration] = [:]

    /// The ledger of the start `epoch`, on `time`.
    package init(epoch: AgentStartEpoch, time: TimeSource) {
        self.epoch = epoch
        self.time = time
    }

    /// The expiry of a token issued now, as an offset from the start.
    func expiryOfNewToken() -> Duration {
        epoch.elapsed(on: time) + Self.lifetime
    }

    /// Accepts `state` once: refused when it is of another start, expired, or used before; `full` when 1,024 unexpired
    /// entries are held, so nothing is evicted that could still be replayed.
    func accept(_ state: ConfirmationState) -> ConfirmationAcceptance {
        let now = epoch.elapsed(on: time)
        guard state.epoch == epoch.bytes, state.expires > now else {
            return .refused
        }
        used = used.filter { $0.value > now }
        guard used[state.nonce] == nil else {
            return .refused
        }
        guard used.count < Self.capacity else {
            return .full
        }
        used[state.nonce] = state.expires
        return .accepted
    }

    /// How many entries the used set holds now.
    package var usedCount: Int {
        used.count
    }
}

/// What the ledger did with a confirmation state.
enum ConfirmationAcceptance: Sendable, Hashable {
    /// Fresh: the confirmation counts.
    case accepted
    /// Of another start, expired, used before, or for other arguments: asked again.
    case refused
    /// The used set holds 1,024 unexpired entries: `busy`.
    case full
}

/// What a confirmation token or a confirmation's `requestState` seals (agent access 4.7, 4.8), beside the client,
/// account and tool its associated data binds: the argument digest, the prompt keys answered before, the key being
/// asked, the expiry as an offset from the agent's start, the start epoch and a nonce for single use.
struct ConfirmationState: TokenState {
    /// SHA-256 of the call's decoded input.
    let arguments: [UInt8]
    /// The prompt keys confirmed in earlier rounds.
    let answered: [String]
    /// The prompt key this token asks.
    let asking: String
    /// The expiry, as an offset from the agent's start.
    let expires: Duration
    /// The start epoch.
    let epoch: [UInt8]
    /// 16 random bytes.
    let nonce: [UInt8]

    /// A state from its parts.
    init(arguments: [UInt8], answered: [String], asking: String, expires: Duration, epoch: [UInt8], nonce: [UInt8]) {
        self.arguments = arguments
        self.answered = answered
        self.asking = asking
        self.expires = expires
        self.epoch = epoch
        self.nonce = nonce
    }

    /// Decodes the state; the expiry is whole milliseconds.
    init(json: JSONView) throws(JSONDecodingError) {
        arguments = try Self.bytes(json, "arguments")
        answered = try json.decode([String].self, at: "answered")
        asking = try json.decode(String.self, at: "asking")
        expires = .milliseconds(try json.decode(Int64.self, at: "expires_ms"))
        epoch = try Self.bytes(json, "epoch")
        nonce = try Self.bytes(json, "nonce")
    }

    /// Encodes the state.
    func jsonValue() -> JSONValue {
        let millis = expires.components.seconds.multipliedReportingOverflow(by: 1_000).partialValue
            .addingReportingOverflow(expires.components.attoseconds / 1_000_000_000_000_000).partialValue
        return [
            "arguments": .string(Base64URL.encode(Data(arguments))), "answered": answered.jsonValue(), "asking": .string(asking),
            "expires_ms": millis.jsonValue(), "epoch": .string(Base64URL.encode(Data(epoch))), "nonce": .string(Base64URL.encode(Data(nonce))),
        ]
    }

    /// The base64url bytes at `key`.
    private static func bytes(_ json: JSONView, _ key: JSONKey) throws(JSONDecodingError) -> [UInt8] {
        guard let bytes = try? Base64URL.decode(try json.decode(String.self, at: key)) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.confirmation.bytes")))
        }
        return Array(bytes)
    }

    /// 16 fresh random bytes.
    static func freshNonce() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return RandomBytes.bytes(count: 16, using: &generator)
    }
}

/// What a step's `requestState` seals (agent access 4.7, 4.8), beside the client, account and tool its associated data
/// binds: the step and the argument digest. It carries no epoch and no expiry of its own: it only names a stored step,
/// whose own 24 hours bound it, and replaying it only re-reads the step's answer.
struct StepRequestState: TokenState {
    /// The step's id bytes.
    let step: [UInt8]
    /// SHA-256 of the call's decoded input.
    let arguments: [UInt8]

    /// A state from its parts.
    init(step: [UInt8], arguments: [UInt8]) {
        self.step = step
        self.arguments = arguments
    }

    /// Decodes `{step, arguments}`.
    init(json: JSONView) throws(JSONDecodingError) {
        guard let step = try? Base64URL.decode(try json.decode(String.self, at: "step")),
            let arguments = try? Base64URL.decode(try json.decode(String.self, at: "arguments"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.stepState.bytes")))
        }
        self.step = Array(step)
        self.arguments = Array(arguments)
    }

    /// Encodes `{step, arguments}`.
    func jsonValue() -> JSONValue {
        ["step": .string(Base64URL.encode(Data(step))), "arguments": .string(Base64URL.encode(Data(arguments)))]
    }
}

/// The schema of a confirmation's form request (agent access 4.7): one boolean, so no form Fabric sends can ask for a
/// secret (the unit test scans every prompt's schema).
enum ConfirmationForm {
    /// `{"type":"object","properties":{"confirm":{"type":"boolean",...}},"required":["confirm"]}`.
    static let schema: JSONValue = [
        "type": "object",
        "properties": ["confirm": ["type": "boolean", "title": "Confirm", "description": "Whether to go ahead.", "default": true]],
        "required": ["confirm"],
    ]

    /// Whether an elicitation answer accepts: `action` `accept` with `confirm` not false.
    static func answer(_ view: JSONView) -> ConfirmationAnswer {
        guard let action = try? view.decode(String.self, at: "action") else {
            return .dismissed
        }
        switch action {
        case "accept":
            if let content = try? view.member("content"), let confirm = try? content.decode(Bool.self, at: "confirm"), !confirm {
                return .declined
            }
            return .accepted
        case "decline": return .declined
        default: return .dismissed
        }
    }
}

/// How the user answered a confirmation's form.
enum ConfirmationAnswer: Sendable, Hashable {
    /// Accepted.
    case accepted
    /// Declined.
    case declined
    /// Cancelled or dismissed without a choice.
    case dismissed
}
