internal import FabricCore
package import FabricJSON
package import FabricStore
internal import os

/// Reads one command's status from committed data, in any process (agent access 6.3, CR-W12-50): the account store's
/// intent row with its park or terminal reason and the kind's registered reading, the withdrawal marker, and the
/// inbox row. It reads only committed data, so the app and the agent read the same status whoever owns the account.
///
/// | Found | Status |
/// |-------|--------|
/// | an intent row | the kind's reading combined with the intent's state (below) |
/// | a withdrawal marker | `cancelled` (withdrawn before import, `work.withdrawCommand`) |
/// | the payload `AgentCommands` kept, its intent deleted after a cancel | `cancelled` |
/// | the payload kept, its intent deleted after it failed (dismissed, discarded or superseded) | `failed` with the kind's meaning of the reason |
/// | the payload kept, its intent deleted at success or never made | the kind's own data: `succeeded`, or `running` while the effect is not visible yet |
/// | the inbox row | `queued` |
/// | none of them | `unknown` (never submitted here, or long gone) |
///
/// The store is read before and after the inbox, so a command the owner imports between the two reads is still found.
/// For an intent row: `succeeded` takes the kind's success value; `failed` a reason the kind registered or the shared
/// terminal reason; `cancelled` is `cancelled`; a park whose reason needs the user is `needsUser` with the park's sheet
/// as destination, any other park a wait; a live intent follows the kind's reading (a membership that already holds,
/// a record that needs the user), else `running`.
///
/// ```swift
/// let reader = OperationStatusReader(kinds: kinds)
/// switch try await reader.status(of: id, kind: SendRoomEventCommand.kind, readers: pool, inbox: inbox) { case .found(let status): ... case .unknown: ... }
/// ```
package struct OperationStatusReader: Sendable {
    /// The registered kinds.
    private let kinds: RegisteredKinds

    /// A reader over `kinds`.
    package init(kinds: RegisteredKinds) {
        self.kinds = kinds
    }

    /// The status of command `id` of `kind`, of the account whose store `readers` read and whose inbox is `inbox`.
    package func status(of id: CommandID, kind: CommandKindID, readers: ReaderPool, inbox: any InboxPresence) async throws(StoreFailure) -> OperationLookup {
        let kinds = kinds
        let first = try await readers.read { snapshot throws(StoreFailure) in try kinds.storedStatus(of: id, kind: kind, in: snapshot) }.value
        if case .found(let status) = first {
            return .found(status)
        }
        if try await inbox.contains(id) {
            return .found(.queued)
        }
        return try await readers.read { snapshot throws(StoreFailure) in try kinds.storedStatus(of: id, kind: kind, in: snapshot) }.value
    }
}

/// A command's status as found, or that nothing names it.
package enum OperationLookup: Sendable, Hashable {
    /// The status.
    case found(KindStatus)
    /// No intent, withdrawal or inbox row names the command.
    case unknown
}

/// Whether an account's inbox holds a command (the queued arm of `OperationStatusReader`); any process may ask.
package protocol InboxPresence: Sendable {
    /// Whether the inbox holds a row of `id`.
    func contains(_ id: CommandID) async throws(StoreFailure) -> Bool
}

/// The inbox database answers by reading its rows in pages.
extension InboxWriter: InboxPresence {
    /// Whether a row of `id` is in the inbox, read readable or not.
    package func contains(_ id: CommandID) async throws(StoreFailure) -> Bool {
        var position = InboxPosition.oldest
        while true {
            let entries = try await entries(from: position, limit: 256)
            if entries.contains(where: { $0.commandID == id }) {
                return true
            }
            guard entries.count == 256, let last = entries.last else {
                return false
            }
            position = .after(last.sequence)
        }
    }
}

/// The registered command kinds of one composition (agent access 6.3): the production kinds, plus the fixture kinds in
/// the test host. A kind not registered here reads `unknown` for its live intents' kind status and `running` otherwise.
package struct RegisteredKinds: Sendable {
    /// The registrations by intent kind.
    let byIntentKind: [IntentKindID: any ErasedKindRegistration]
    /// The registrations by command kind.
    private let byCommandKind: [CommandKindID: any ErasedKindRegistration]

    /// The kinds of `registrations`; a kind named twice is refused.
    package init(_ registrations: [KindRegistration]) throws(KindRegistrationError) {
        var intents: [IntentKindID: any ErasedKindRegistration] = [:]
        var commands: [CommandKindID: any ErasedKindRegistration] = [:]
        for registration in registrations {
            guard commands[registration.box.commandKind] == nil else {
                throw .duplicate(registration.box.commandKind)
            }
            commands[registration.box.commandKind] = registration.box
            for intent in registration.box.intentKinds {
                guard intents[intent] == nil else {
                    throw .duplicateIntentKind(intent)
                }
                intents[intent] = registration.box
            }
        }
        byIntentKind = intents
        byCommandKind = commands
    }

    /// The command kinds registered.
    package var commandKinds: Set<CommandKindID> {
        Set(byCommandKind.keys)
    }

    /// The needs-user reasons each command kind declares its own readings return, which AA-T16 checks.
    package var needsUserReasons: [CommandKindID: [RegisteredNeedsUser]] {
        byCommandKind.mapValues(\.needsUserReasons)
    }

    /// The preview of a prepared command of `kind` whose payload is `payload`, before anything is imported (agent
    /// access 4.7): what a step's sheet draws under the step, with the Fabric line of a value whose class needs the
    /// step. `unavailable` for a kind not registered here or a payload that does not decode as the kind's.
    package func preview(ofPrepared kind: CommandKindID, payload: JSONView) -> PreviewLookup {
        byCommandKind[kind]?.preview(ofPayload: payload) ?? .unavailable
    }

    /// The status the account store shows for command `id` of `kind`.
    package func storedStatus(of id: CommandID, kind: CommandKindID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OperationLookup {
        let intent = IntentID(id)
        if case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) {
            return .found(try status(of: header, command: id, in: snapshot))
        }
        if try WithdrawnCommands.isWithdrawn(id, in: snapshot) {
            return .found(.cancelled)
        }
        guard let registration = byCommandKind[kind], case .found(let kept) = try AgentCommands.payload(of: id, in: snapshot), kept.kind == kind else {
            return .unknown
        }
        let after: AfterIntent
        switch kept.end {
        case .cancelled: return .found(.cancelled)
        case .failed(let reason): return .found(.failed(try registration.failure(of: reason, payload: kept.payload.root, in: snapshot)))
        case .succeeded(let final): after = .succeeded(final)
        case .noneRecorded: after = .noIntent
        }
        switch try registration.reading(afterIntentOf: id, payload: kept.payload.root, after: after, in: snapshot) {
        case .succeeded(let success): return .found(.succeeded(success.success))
        case .notYetVisible: return .found(.running(.unmeasured))
        case .needsUser(let reason): return .found(.needsUser(reason))
        case .failed(let reason): return .found(.failed(.registered(reason)))
        case .unknown: return .unknown
        }
    }

    /// The kind's reading of command `id`, whose succeeded intent row is kept for display, from its own data over the
    /// kept payload and the row's state; `unknown` when no payload of `kind` was kept or the kind is not registered.
    private func finished(_ id: CommandID, kind: CommandKindID, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FinishedReading<RegisteredSuccessValue>
    {
        guard let registration = byCommandKind[kind], case .found(let kept) = try AgentCommands.payload(of: id, in: snapshot), kept.kind == kind,
            let loaded = try IntentRecords.load(IntentID(id), in: snapshot), let final = try? FinalIntentState(loaded)
        else {
            return .unknown
        }
        return try registration.reading(afterIntentOf: id, payload: kept.payload.root, after: .succeeded(final), in: snapshot)
    }

    /// The status of an imported command's intent.
    func status(of header: IntentHeader, command: CommandID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindStatus {
        let reading = try byIntentKind[header.kind]?.reading(of: header, in: snapshot) ?? .followIntent
        switch header.state {
        case .cancelled:
            return .cancelled
        case .failed:
            if case .failed(let reason) = reading {
                return .failed(.registered(reason))
            }
            let reason: TerminalReason =
                switch header.terminalReason {
                case .known(let reason): reason
                case .absent, .unreadable: .localFault
                }
            guard let registration = byIntentKind[header.kind], case .found(let kept) = try AgentCommands.payload(of: command, in: snapshot),
                kept.kind == registration.commandKind
            else {
                return .failed(.terminal(reason))
            }
            return .failed(try registration.failure(of: reason, payload: kept.payload.root, in: snapshot))
        case .succeeded:
            switch reading {
            case .succeeded(let success): return .succeeded(success.success)
            case .running(let progress): return .running(progress)
            case .waiting(let reason): return .waiting(reason)
            case .needsUser(let reason): return .needsUser(reason)
            case .failed(let reason): return .failed(.registered(reason))
            case .followIntent: break
            }
            if let registration = byIntentKind[header.kind] {
                switch try finished(command, kind: registration.commandKind, in: snapshot) {
                case .succeeded(let success): return .succeeded(success.success)
                case .notYetVisible: return .running(.unmeasured)
                case .needsUser(let reason): return .needsUser(reason)
                case .failed(let reason): return .failed(.registered(reason))
                case .unknown: break
                }
            }
            Log.intents.fault("a succeeded intent of kind \(header.kind.rawValue, privacy: .public) has no registered success value")
            return .running(.unmeasured)
        case .parked:
            // A kind that registers its own needs-user reason for its park (a fixture's `fixture_compare`, agent access
            // 7.4) is read by it; any other park by the shared reading of its reason.
            if case .needsUser(let reason) = reading {
                return .needsUser(reason)
            }
            switch header.parkReason {
            case .known(let reason): return .parked(reason, opening: command)
            case .absent, .unreadable: return .waiting(.forOwner)
            }
        case .pending, .awaitingObservation:
            switch reading {
            case .followIntent, .failed: return .running(.unmeasured)
            case .running(let progress): return .running(progress)
            case .waiting(let reason): return .waiting(reason)
            case .needsUser(let reason): return .needsUser(reason)
            case .succeeded(let success): return .succeeded(success.success)
            }
        }
    }

}

extension KindStatus {
    /// The status of work parked for `reason` whose park sheet opens the intent of `command` (agent access 4.7): the
    /// user's password, the identity gate or the unverified devices, and a conflicting change, need the user in Fabric;
    /// a signed-out account waits for its sign-in; anything else waits for the owner. A kind whose dependent send is
    /// parked (a direct chat's first message) names that send's intent here.
    package static func parked(_ reason: ParkReason, opening command: CommandID) -> KindStatus {
        switch reason {
        case .interactiveAuthRequired:
            .needsUser(
                NeedsUserReason(
                    wait: .forYouInFabric, sentence: "Fabric needs your password to finish this.", destination: .parkedIntent(command),
                    answer: .parkSheet(reason)))
        case .blockedByPolicy:
            .needsUser(
                NeedsUserReason(
                    wait: .forYouInFabric, sentence: "Fabric needs you to check who receives this.", destination: .parkedIntent(command),
                    answer: .parkSheet(reason)))
        case .documentNeedsAttention:
            .needsUser(
                NeedsUserReason(
                    wait: .forYouInFabric, sentence: "Fabric needs you to resolve a conflicting change.", destination: .parkedIntent(command),
                    answer: .parkSheet(reason)))
        case .noConnection:
            .needsUser(
                NeedsUserReason(
                    wait: .held, sentence: "Fabric held this because there was no connection for over an hour. It goes out only if you choose Send Now in Fabric.",
                    destination: .parkedIntent(command), answer: .parkSheet(reason)))
        case .signedOut: .waiting(.forSignIn)
        case .accountRestricted, .storageUnavailable, .dependencyFailed: .waiting(.forOwner)
        }
    }
}

/// One kind's registration in a `RegisteredKinds` table.
package struct KindRegistration: Sendable {
    /// The erased registration.
    let box: any ErasedKindRegistration

    /// The registration of `payload`, whose imported commands become intents of `intentKinds`.
    package init<Payload: RegisteredCommandPayload>(_ payload: Payload.Type, intentKinds: Set<IntentKindID>) {
        box = TypedKindRegistration<Payload>(intentKinds: intentKinds)
    }

    /// The command kind.
    package var commandKind: CommandKindID {
        box.commandKind
    }

    /// The kind's own failure reasons, which a failed report renders with their codes (agent access 10.2, AA-T9).
    package var failureReasons: [KindFailureReason] {
        box.failureReasons
    }
}

/// Why a kind table could not be built.
package enum KindRegistrationError: Error, Sendable, Equatable {
    /// Two registrations name this command kind.
    case duplicate(CommandKindID)
    /// Two registrations name this intent kind.
    case duplicateIntentKind(IntentKindID)
}

/// A registration with its payload type erased.
protocol ErasedKindRegistration: Sendable {
    /// The command kind.
    var commandKind: CommandKindID { get }
    /// The intent kinds its commands become.
    var intentKinds: Set<IntentKindID> { get }
    /// The kind's own failure reasons.
    var failureReasons: [KindFailureReason] { get }
    /// The needs-user reasons the kind declares its own readings return.
    var needsUserReasons: [RegisteredNeedsUser] { get }
    /// The kind's reading of an imported command, its success erased; a needs-user reason the kind does not declare
    /// reads as running.
    func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RegisteredSuccessValue>
    /// The kind's reading of command `payload` with no live intent row, its success erased; a payload that does not
    /// decode as the kind's reads `unknown`, and a needs-user reason the kind does not declare `notYetVisible`.
    func reading(afterIntentOf command: CommandID, payload: JSONView, after: AfterIntent, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FinishedReading<RegisteredSuccessValue>
    /// What a failed intent's terminal reason means for command `payload`; a payload that does not decode as the
    /// kind's keeps the shared reason.
    func failure(of reason: TerminalReason, payload: JSONView, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindFailure
    /// The preview of an imported command, read from its intent.
    func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup
    /// The preview of a prepared command's payload; one that does not decode as the kind's is `unavailable`.
    func preview(ofPayload payload: JSONView) -> PreviewLookup
}

/// A registered success as an erased reading carries it.
struct RegisteredSuccessValue: KindSuccess {
    /// The registered success.
    let success: RegisteredSuccess

    /// Never decoded: erased readings are built in memory.
    init(json: JSONView) throws(JSONDecodingError) {
        throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.erasedSuccess.decode")))
    }

    /// A value wrapping `success`.
    init(_ success: RegisteredSuccess) {
        self.success = success
    }

    /// The success's own value.
    func jsonValue() -> JSONValue {
        success.value
    }
}

/// The registration of one payload type.
struct TypedKindRegistration<Payload: RegisteredCommandPayload>: ErasedKindRegistration {
    /// The intent kinds its commands become.
    let intentKinds: Set<IntentKindID>

    /// The payload's kind.
    var commandKind: CommandKindID {
        Payload.kind
    }

    /// The payload's registered failure reasons.
    var failureReasons: [KindFailureReason] {
        Payload.failureReasons
    }

    /// The payload's declared needs-user reasons.
    var needsUserReasons: [RegisteredNeedsUser] {
        Payload.needsUserReasons
    }

    /// The payload's reading with its success registered.
    func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RegisteredSuccessValue> {
        switch try Payload.reading(of: intent, in: snapshot) {
        case .followIntent: .followIntent
        case .running(let progress): .running(progress)
        case .waiting(let reason): .waiting(reason)
        case .needsUser(let reason): declares(reason, reading: intent.id) ? .needsUser(reason) : .running(.unmeasured)
        case .succeeded(let success): .succeeded(RegisteredSuccessValue(RegisteredSuccess(kind: Payload.kind, success: success)))
        case .failed(let reason): .failed(reason)
        }
    }

    /// Whether the payload declares `reason` (`RegisteredCommandPayload.needsUserReasons`). A reason it does not declare
    /// is a fault in the kind, read as running, so no reason AA-T16 never checked reaches a sheet or `answerNeedsUser`,
    /// and the kind's own status test fails until it declares it.
    private func declares(_ reason: NeedsUserReason, reading intent: IntentID) -> Bool {
        guard Payload.needsUserReasons.contains(where: { $0.declares(reason, reading: intent) }) else {
            Log.intents.fault("kind \(Payload.kind.rawValue, privacy: .public) read a needs-user reason it does not declare")
            return false
        }
        return true
    }

    /// The kind's own reason for `reason`, else the shared one.
    func failure(of reason: TerminalReason, payload: JSONView, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindFailure {
        guard let decoded = try? Payload(json: payload) else {
            return .terminal(reason)
        }
        switch try Payload.failure(of: reason, payload: decoded, in: snapshot) {
        case .registered(let registered): return .registered(registered)
        case .shared: return .terminal(reason)
        }
    }

    /// The payload's preview of its intent.
    func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        try Payload.preview(of: intent, in: snapshot)
    }

    /// The decoded payload's own preview.
    func preview(ofPayload payload: JSONView) -> PreviewLookup {
        guard let decoded = try? Payload(json: payload) else {
            return .unavailable
        }
        return .preview(decoded.preview)
    }

    /// The payload's reading after its intent, with its success registered.
    func reading(afterIntentOf command: CommandID, payload: JSONView, after: AfterIntent, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FinishedReading<RegisteredSuccessValue>
    {
        guard let decoded = try? Payload(json: payload) else {
            return .unknown
        }
        switch try Payload.reading(afterIntentOf: command, payload: decoded, after: after, in: snapshot) {
        case .succeeded(let success): return .succeeded(RegisteredSuccessValue(RegisteredSuccess(kind: Payload.kind, success: success)))
        case .notYetVisible: return .notYetVisible
        case .needsUser(let reason): return declares(reason, reading: IntentID(command)) ? .needsUser(reason) : .notYetVisible
        case .failed(let reason): return .failed(reason)
        case .unknown: return .unknown
        }
    }
}
