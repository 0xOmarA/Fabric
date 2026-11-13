internal import FabricCore
package import FabricStore

/// How a `ProcessSignal` travels as a `DistributedNotificationCenter` notification (backbone 2.5, F13, F-PN6): the
/// case is the notification's name under the channel's namespace, and the object string carries the posting
/// instance and, for the account-scoped cases, the account key. Nothing else travels: signals are payload-free
/// wakeups and receivers read the stores.
///
/// One name per case is what makes the set append-only across builds: a process observes only the names it knows,
/// so a case a newer build adds is never delivered to an older process at all (backbone 2.5), and the server does
/// not wake processes for names nobody observes.
///
/// | Signal | Name | Object |
/// |---|---|---|
/// | `storeCommitted(key)` | `<namespace>.signal.storeCommitted` | `<sender>|<key>` |
/// | `accountsChanged` | `<namespace>.signal.accountsChanged` | `<sender>` |
///
/// ```swift
/// let format = SignalWireFormat(namespace: BuildIdentity.bundleIdentifier)
/// let wire = format.encode(.storeCommitted(key), from: sender)
/// let decoded = format.decode(name: wire.name, object: wire.object)   // .signal(.storeCommitted(key), from: sender)
/// ```
package struct SignalWireFormat: Sendable, Equatable {
    /// The prefix of every name: the channel's bundle identifier in production, so two channels never wake each
    /// other, and a namespace of its own in a test.
    package let namespace: String

    /// A format under `namespace`.
    package init(namespace: String) {
        self.namespace = namespace
    }

    /// The notification name and object of `signal` posted by `sender`.
    package func encode(_ signal: ProcessSignal, from sender: SignalSender) -> WireSignal {
        switch signal {
        case .storeCommitted(let key): wire(.storeCommitted, sender, key)
        case .commandsSubmitted(let key): wire(.commandsSubmitted, sender, key)
        case .yieldRequested(let key): wire(.yieldRequested, sender, key)
        case .ownershipReleased(let key): wire(.ownershipReleased, sender, key)
        case .sealingAccessRequested(let key): wire(.sealingAccessRequested, sender, key)
        case .accountsChanged: wire(.accountsChanged, sender)
        case .agentStatusChanged: wire(.agentStatusChanged, sender)
        case .activationRequested: wire(.activationRequested, sender)
        case .logExportRequested: wire(.logExportRequested, sender)
        case .agentAccessChanged: wire(.agentAccessChanged, sender)
        case .logExportWritten: wire(.logExportWritten, sender)
        case .quitRequested: wire(.quitRequested, sender)
        }
    }

    /// The signal a received notification carries, or why it carries none.
    package func decode(name: String, object: String) -> SignalDecoding {
        guard let kind = SignalKind.allCases.first(where: { self.name(of: $0) == name }) else {
            return .notASignal
        }
        let fields = object.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
        guard let first = fields.first, let sender = try? SignalSender(token: first) else {
            return .malformed
        }
        let rest = Array(fields.dropFirst())
        switch kind {
        case .storeCommitted: return Self.keyed(rest, sender) { .storeCommitted($0) }
        case .commandsSubmitted: return Self.keyed(rest, sender) { .commandsSubmitted($0) }
        case .yieldRequested: return Self.keyed(rest, sender) { .yieldRequested($0) }
        case .ownershipReleased: return Self.keyed(rest, sender) { .ownershipReleased($0) }
        case .sealingAccessRequested: return Self.keyed(rest, sender) { .sealingAccessRequested($0) }
        case .accountsChanged: return Self.global(rest, sender, .accountsChanged)
        case .agentStatusChanged: return Self.global(rest, sender, .agentStatusChanged)
        case .activationRequested: return Self.global(rest, sender, .activationRequested)
        case .logExportRequested: return Self.global(rest, sender, .logExportRequested)
        case .agentAccessChanged: return Self.global(rest, sender, .agentAccessChanged)
        case .logExportWritten: return Self.global(rest, sender, .logExportWritten)
        case .quitRequested: return Self.global(rest, sender, .quitRequested)
        }
    }

    /// Every notification name this build observes, one per case.
    package var observedNames: [String] {
        SignalKind.allCases.map(name(of:))
    }

    /// The separator between the sender and the account key.
    private static let separator: Character = "|"

    /// The name of a case.
    private func name(of kind: SignalKind) -> String {
        namespace + ".signal." + kind.rawValue
    }

    /// The wire form of a global case.
    private func wire(_ kind: SignalKind, _ sender: SignalSender) -> WireSignal {
        WireSignal(name: name(of: kind), object: sender.token)
    }

    /// The wire form of an account-scoped case.
    private func wire(_ kind: SignalKind, _ sender: SignalSender, _ key: AccountKey) -> WireSignal {
        WireSignal(name: name(of: kind), object: sender.token + String(Self.separator) + key.rawValue)
    }

    /// An account-scoped signal from the fields after the sender: exactly one valid account key.
    private static func keyed(_ fields: [String], _ sender: SignalSender, _ make: (AccountKey) -> ProcessSignal) -> SignalDecoding {
        guard fields.count == 1, let key = try? AccountKey(fields[0]) else {
            return .malformed
        }
        return .signal(make(key), from: sender)
    }

    /// A global signal: nothing may follow the sender.
    private static func global(_ fields: [String], _ sender: SignalSender, _ signal: ProcessSignal) -> SignalDecoding {
        fields.isEmpty ? .signal(signal, from: sender) : .malformed
    }
}

/// One signal as a distributed notification.
package struct WireSignal: Sendable, Equatable {
    /// The notification name.
    package let name: String
    /// The object string.
    package let object: String
}

/// What a received distributed notification carries.
package enum SignalDecoding: Sendable, Equatable {
    /// A signal, and the instance that posted it.
    case signal(ProcessSignal, from: SignalSender)
    /// The name is none of this build's signal names.
    case notASignal
    /// The name is a signal's, but the object is not of the format (a foreign or damaged post): ignored.
    case malformed
}

/// The posting instance of a signal: 16 random hex digits per `DistributedProcessSignals`, so an instance can drop
/// its own posts, which its process's loopback already delivered locally (`LoopbackSignals`).
package struct SignalSender: Sendable, Hashable {
    /// Sixteen lower-case hex digits.
    package let token: String

    /// A fresh random sender.
    package static func random() -> SignalSender {
        SignalSender(validated: LowerHex.encode((0..<8).map { _ in UInt8.random(in: .min ... .max) }))
    }

    /// Validates sixteen lower-case hex digits.
    package init(token: String) throws(SignalWireError) {
        guard token.utf8.count == 16, LowerHex.isLowerHex(token) else {
            throw .malformedSender
        }
        self.token = token
    }

    /// Wraps a token known to be valid.
    private init(validated token: String) {
        self.token = token
    }
}

/// The cases of `ProcessSignal` as names on the wire; the raw value is the last component of the notification name
/// and never changes once released.
enum SignalKind: String, CaseIterable, Sendable {
    /// `storeCommitted`.
    case storeCommitted
    /// `commandsSubmitted`.
    case commandsSubmitted
    /// `yieldRequested`.
    case yieldRequested
    /// `ownershipReleased`.
    case ownershipReleased
    /// `accountsChanged`.
    case accountsChanged
    /// `agentStatusChanged`.
    case agentStatusChanged
    /// `activationRequested`.
    case activationRequested
    /// `sealingAccessRequested`.
    case sealingAccessRequested
    /// `logExportRequested`.
    case logExportRequested
    /// `agentAccessChanged`.
    case agentAccessChanged
    /// `logExportWritten`.
    case logExportWritten
    /// `quitRequested`.
    case quitRequested
}

/// Lower-case hex text of bytes, for the random tokens of this module.
enum LowerHex {
    /// The digits.
    private static let digits = Array("0123456789abcdef".utf8)

    /// Two lower-case hex digits per byte.
    static func encode(_ bytes: [UInt8]) -> String {
        String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }, as: UTF8.self)
    }

    /// Whether every character of `text` is a lower-case hex digit.
    static func isLowerHex(_ text: String) -> Bool {
        text.utf8.allSatisfy { digits.contains($0) }
    }
}

/// Why a wire value did not parse.
package enum SignalWireError: Error, Sendable, Equatable {
    /// The sender token is not sixteen lower-case hex digits.
    case malformedSender
}
