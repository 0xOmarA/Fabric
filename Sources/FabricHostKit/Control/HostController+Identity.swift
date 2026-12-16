internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricCrypto
internal import FabricE2EE
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import FabricWork
internal import Foundation
internal import Synchronization

/// The `identity` control line: EI 1.28's identity operations as the security sheet starts them, run by the account's
/// owner (this host must own it) and answered when the operation ended.
///
/// ```
/// {"cmd": "identity", "args": {"account": "…", "operation": "setupRecovery", "password": "…"}}
/// ← {"id": 9, "ok": true, "result": {"operation": "…", "outcome": "succeeded", "key": "<unpadded Base64>"}}
/// ```
///
/// | `operation` | Started as | Answer besides `operation` and `outcome` |
/// |---|---|---|
/// | `bootstrapCrossSigning` | `PreparedIdentityOperation.bootstrapCrossSigning()` | |
/// | `setupRecovery` | `PreparedIdentityOperation.setupRecovery(.random)` | `key`: the new secret-storage key |
/// | `resetIdentity` | `PreparedIdentityOperation.resetIdentity()` | `key`: the new secret-storage key |
/// | `enableBackup` | `PreparedIdentityOperation.enableBackup(defaultKey:)` | `version`: the backup version the store holds |
/// | `resetBackup` | `PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey:)` | `version`; after `consentRequired`, `serverOnlyKeys`: the server's key count the consent names |
/// | `status` | nothing: the account's last operation this root noted, its challenges answered with `password` when one is given | the noted `key` of that operation |
///
/// The operation and its sealed material are committed in one transaction of the owner's writer, as the command
/// handler at import does (EI 1.34), and the owner's intent engine runs it. When it parks at the interactive
/// authentication of its identity upload, the line answers the server's challenge with `password` (EI 1.9), at most
/// three times. The answer's `outcome` is the journal's end (`IdentityOperationEnd`'s case name); an intent that stops
/// where the line cannot move it (parked for anything but the challenge, failed or cancelled before the journal ended)
/// is answered with `parked`, `failed` or `cancelled` and its `reason`, and one whose journal row is gone with `unknown`.
///
/// The sheet shows a new recovery key before the operation runs; the line notes it with the operation in the root's
/// `host-recovery-keys.jsonl` (`RecoveryKeyNotes`), as the user would write it down, so a host started after a kill can
/// answer `status` with the key, and `enableBackup` and `resetBackup` enter the user's newest noted key that opens the
/// default key of secret storage (waiting until sync has stored the default key it describes), as the user types it
/// into the sheet; only the key of an operation noted as `succeeded` is entered.
extension HostController {
    /// Runs the operation of `arguments` and answers how it ended.
    func identity(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "identity")
        let request = try IdentityRequest(name: try arguments.required(String.self, "operation", of: "identity"))
        let owner = try await owned(account, for: "identity")
        let device = try await identityDevice(of: account)
        let notes = RecoveryKeyNotes(file: environment.paths.root.appending(path: "host-recovery-keys.jsonl", directoryHint: .notDirectory))
        let run = IdentityRun(owner: owner, device: device, context: commitContext, clock: OpenedClock.continuous(of: environment.time.source))
        switch request {
        case .status:
            guard let noted = try notes.last(of: account) else {
                throw .hostFailure("identity status: no operation of the account was noted")
            }
            let password = try arguments.optional(String.self, "password", of: "identity").map(Passphrase.init)
            let end = try await run.awaitEnd(noted.operation, password: password)
            try notes.recordEnd(of: noted.operation, end)
            return try await answer(noted, end: end, run: run)
        case .start(let kind):
            let password = Passphrase(try arguments.required(String.self, "password", of: "identity"))
            let prepared = try await prepare(kind, run: run, notes: notes)
            let operation = IntentID.random()
            let noted = NotedOperation(user: device.user, account: account, operation: operation, kind: kind, key: try NotedKey(prepared.recoveryKey))
            try notes.append(noted)
            try await run.start(prepared, id: operation)
            let end = try await run.awaitEnd(operation, password: password)
            try notes.recordEnd(of: operation, end)
            return try await answer(noted, end: end, run: run)
        }
    }

    /// Operation `kind` prepared as the sheet prepares it.
    private func prepare(_ kind: IdentityLineOperation, run: IdentityRun, notes: RecoveryKeyNotes) async throws(ControlFailure)
        -> PreparedIdentityOperation
    {
        do {
            switch kind {
            case .bootstrapCrossSigning: return try PreparedIdentityOperation.bootstrapCrossSigning()
            case .setupRecovery: return try PreparedIdentityOperation.setupRecovery(.random)
            case .resetIdentity: return try PreparedIdentityOperation.resetIdentity()
            case .enableBackup: return try PreparedIdentityOperation.enableBackup(defaultKey: try await run.enteredDefaultKey(notes))
            case .resetBackup: return try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: try await run.enteredDefaultKey(notes))
            }
        } catch let failure as ControlFailure {
            throw failure
        } catch {
            throw .hostFailure("the operation could not be prepared: \(error)")
        }
    }

    /// The answer of `noted`, which ended as `end`.
    private func answer(_ noted: NotedOperation, end: OperationEndReading, run: IdentityRun) async throws(ControlFailure) -> JSONValue {
        var answer = JSONObject(members: [
            JSONObject.Member(key: "operation", value: .string(noted.operation.description)),
            JSONObject.Member(key: "outcome", value: .string(end.name)),
        ])
        if case .noted(let key) = noted.key {
            answer["key"] = .string(key.base64)
        }
        if case .intentStopped(let stop) = end {
            answer["reason"] = .string(stop.reason)
        }
        if noted.kind.replacesBackup, let version = try await run.backupVersion() {
            answer["version"] = .string(version)
        }
        if case .ended(.consentRequired) = end, case .keysAtRisk(let count) = try await run.consentRequest(noted.operation) {
            answer["serverOnlyKeys"] = .number(JSONNumber(count))
        }
        return .object(answer)
    }

    /// The account's device as the registry names it.
    func identityDevice(of account: AccountKey) async throws(ControlFailure) -> OwnDevice {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await environment.registry.account(account)
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        guard case .found(let row) = lookup else {
            throw .hostFailure("the registry has no row for the account")
        }
        return OwnDevice(user: row.userId, device: row.deviceId, account: account)
    }
}

/// What an `identity` line asks for.
private enum IdentityRequest {
    /// How the account's last noted operation ended.
    case status
    /// A new operation.
    case start(IdentityLineOperation)

    /// The request of an `operation` value.
    init(name: String) throws(ControlFailure) {
        if name == "status" {
            self = .status
        } else if let kind = IdentityLineOperation(rawValue: name) {
            self = .start(kind)
        } else {
            throw .badRequest("identity operation is bootstrapCrossSigning, setupRecovery, resetIdentity, enableBackup, resetBackup or status")
        }
    }
}

/// The operations the `identity` line starts, by their EI 1.28 names.
enum IdentityLineOperation: String, Sendable {
    /// `bootstrapCrossSigning`.
    case bootstrapCrossSigning
    /// `setupRecovery` with a random key.
    case setupRecovery
    /// `resetIdentity`.
    case resetIdentity
    /// `enableBackup`.
    case enableBackup
    /// `resetBackup`, restoring first.
    case resetBackup

    /// Whether the operation creates a backup version, which the answer names.
    var replacesBackup: Bool {
        switch self {
        case .enableBackup, .resetBackup: true
        case .bootstrapCrossSigning, .setupRecovery, .resetIdentity: false
        }
    }
}

/// One identity operation in the owner: its start, the answers to its challenges, its end, and the store reads around
/// it. `answerUIA` (agent access 17.3) answers a parked identity operation's challenge through the same `answer`.
struct IdentityRun: Sendable {
    /// The owner.
    let owner: AccountRuntime
    /// The account's device.
    let device: OwnDevice
    /// The commit context of the line's writes.
    let context: CommitContext
    /// The host's continuous clock, which the wait for the default key runs on.
    let clock: OpenedClock

    /// The most times one operation's challenges are answered: a wrong password is answered by a new challenge.
    private static let answerLimit = 3
    /// How long the entered key waits for sync to store the default key it opens.
    private static let defaultKeyWait = Duration.seconds(60)

    /// Commits `prepared` as operation `id`.
    func start(_ prepared: PreparedIdentityOperation, id: IntentID) async throws(ControlFailure) {
        let operations = IdentityOperations(kinds: owner.kinds)
        do throws(StoreFailure) {
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                try operations.start(prepared, id: id, in: &txn)
            }
        } catch {
            throw .hostFailure("the operation could not start: \(error)")
        }
    }

    /// Waits until operation `id` ended, answering each challenge of its identity upload with `password` (a `status`
    /// line without one waits through them). A journal resumed after a kill before its identity upload asks again, as
    /// the security sheet asks the user again after a restart, so a `status` line with a password answers it.
    func awaitEnd(_ id: IntentID, password: Passphrase?) async throws(ControlFailure) -> OperationEndReading {
        let commits = owner.feed.subscribeToEveryCommit()
        let wake = WakeSignal()
        return try await withTrackedTaskGroup(in: Activity.current, of: Void.self, returning: Result<OperationEndReading, ControlFailure>.self) { group in
            group.addTask("host.identity.commits") {
                for await _ in commits.wakeups {
                    wake.notify()
                }
            }
            defer { group.cancelAll() }
            var answers = 0
            while true {
                let generation = wake.generation
                let state: OperationState
                do throws(ControlFailure) {
                    state = try await read(id)
                } catch {
                    return .failure(error)
                }
                switch state.status {
                case .ended(let end): return .success(.ended(end))
                case .unknown: return .success(.unknown)
                case .running, .compensating: break
                }
                if let password, let challenge = state.challenge {
                    guard answers < Self.answerLimit else {
                        return .failure(.hostFailure("the server refused the password \(Self.answerLimit) times"))
                    }
                    answers += 1
                    do throws(ControlFailure) {
                        try await answer(challenge, of: id, with: password)
                    } catch {
                        return .failure(error)
                    }
                    continue
                }
                if case .stopped(let stop) = state.intent {
                    return .success(.intentStopped(stop))
                }
                await wake.wait(since: generation)
            }
        }.get()
    }

    /// The default key of secret storage as the user enters it: the newest key of `notes` for the user that opens it,
    /// once sync stored it; `nil` when the user noted no key. A noted key that opens nothing within the wait fails.
    func enteredDefaultKey(_ notes: RecoveryKeyNotes) async throws(ControlFailure) -> UnlockedSecretStorageKey? {
        let keys = try notes.keys(of: device.user)
        guard !keys.isEmpty else {
            return nil
        }
        let commits = owner.feed.subscribeToEveryCommit()
        let deadline = clock.now.advanced(by: Self.defaultKeyWait)
        let wake = WakeSignal()
        let clock = clock
        return try await withTrackedTaskGroup(in: Activity.current, of: Void.self, returning: Result<UnlockedSecretStorageKey, ControlFailure>.self) { group in
            group.addTask("host.identity.commits") {
                for await _ in commits.wakeups {
                    wake.notify()
                }
            }
            defer { group.cancelAll() }
            while true {
                let generation = wake.generation
                if let unlocked = await unlockDefault(with: keys) {
                    return .success(unlocked)
                }
                guard clock.now < deadline else {
                    return .failure(.hostFailure("no noted recovery key opens the default key of secret storage"))
                }
                if case .cancelled = await clock.wait(until: deadline, or: wake, since: generation) {
                    return .failure(.hostFailure("the wait for the default key of secret storage was cancelled"))
                }
            }
        }.get()
    }

    /// The backup version the store holds, `nil` when none is known.
    func backupVersion() async throws(ControlFailure) -> String? {
        do throws(StoreFailure) {
            return try await owner.readers.read { snapshot throws(StoreFailure) -> String? in
                guard case .known(let held) = try BackupVersionReading.current(in: snapshot) else {
                    return nil
                }
                return held.version.rawValue
            }.value
        } catch {
            throw .hostFailure("the backup state could not be read: \(error)")
        }
    }

    /// The consent operation `id` asks for once it ended `consentRequired`: the server's key count it names.
    func consentRequest(_ id: IntentID) async throws(ControlFailure) -> BackupConsentRequest {
        do throws(StoreFailure) {
            return try await owner.readers.read { snapshot throws(StoreFailure) in try IdentityOperations.consentRequest(of: id, in: snapshot) }.value
        } catch {
            throw .hostFailure("the operation's consent request could not be read: \(error)")
        }
    }

    /// The first of `keys` that opens the stored default key.
    private func unlockDefault(with keys: [NotedKeyText]) async -> UnlockedSecretStorageKey? {
        guard let contents = try? await owner.readers.read({ snapshot throws(StoreFailure) in try SecretStorageReading.contents(in: snapshot) }).value,
            case .key(let defaultId) = contents.defaultKey
        else {
            return nil
        }
        for key in keys {
            if case .success(let unlocked) = RecoveryValidator.unlock(.recoveryKey(RecoveryKeyText(key.recoveryKey)), against: contents),
                unlocked.keyId == defaultId
            {
                return unlocked
            }
        }
        return nil
    }

    /// The operation's journal status and the challenge it waits on.
    private func read(_ id: IntentID) async throws(ControlFailure) -> OperationState {
        do throws(StoreFailure) {
            return try await owner.readers.read { snapshot throws(StoreFailure) in
                let status = try IdentityOperations.status(of: id, in: snapshot)
                let intent: IntentStanding =
                    switch try IntentRecords.header(of: id, in: snapshot) {
                    case .found(let header): IntentStanding(header)
                    case .noRow: .stopped(IntentStop(outcome: "intentGone", reason: "no intent row"))
                    }
                guard case .found(let payload) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: snapshot) else {
                    return OperationState(status: status, challenge: nil, intent: intent)
                }
                return OperationState(status: status, challenge: payload.pendingChallenge, intent: intent)
            }.value
        } catch {
            throw .hostFailure("the operation could not be read: \(error)")
        }
    }

    /// Answers `challenge` of operation `id` with the password stage.
    func answer(_ challenge: UIAChallenge, of id: IntentID, with password: Passphrase) async throws(ControlFailure) {
        let operations = IdentityOperations(kinds: owner.kinds)
        let auth = UIAAuthData(session: challenge.session, stage: .password(identifier: .user(device.user.rawValue), password: password))
        do throws(StoreFailure) {
            _ = try await owner.writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                try operations.provideAuthentication(auth, to: id, in: &txn)
            }
        } catch {
            throw .hostFailure("the password could not be given: \(error)")
        }
    }
}

/// One read of a running operation.
private struct OperationState: Sendable {
    /// Its journal status.
    let status: IdentityOperationStatus
    /// The challenge it waits on, if it does.
    let challenge: UIAChallenge?
    /// Where its intent stands.
    let intent: IntentStanding
}

/// Where an operation's intent stands for the line: still working toward the journal's end, or stopped where only
/// something outside the line can move it (a park on anything but a challenge the line answers, or a terminal state the
/// journal did not record as its end).
private enum IntentStanding: Sendable {
    /// Pending, awaiting an observation, or parked at a challenge.
    case working
    /// Stopped this way.
    case stopped(IntentStop)

    /// The standing of `header`.
    init(_ header: IntentHeader) {
        switch header.state {
        case .pending, .awaitingObservation:
            self = .working
        case .parked:
            if case .known(.interactiveAuthRequired) = header.parkReason {
                self = .working
            } else {
                self = .stopped(IntentStop(outcome: "parked", reason: String(describing: header.parkReason)))
            }
        case .failed:
            self = .stopped(IntentStop(outcome: "failed", reason: String(describing: header.terminalReason)))
        case .cancelled:
            self = .stopped(IntentStop(outcome: "cancelled", reason: String(describing: header.terminalReason)))
        case .succeeded:
            self = .stopped(IntentStop(outcome: "intentSucceeded", reason: "the journal recorded no end"))
        }
    }
}

/// An operation's intent that stopped without the journal's end.
struct IntentStop: Sendable {
    /// The answer's `outcome`.
    let outcome: String
    /// The answer's `reason`.
    let reason: String
}

/// How an operation the line waited for ended.
enum OperationEndReading: Sendable {
    /// The journal ended this way.
    case ended(IdentityOperationEnd)
    /// The journal has no row: the operation was cancelled or dismissed.
    case unknown
    /// The intent stopped before the journal ended.
    case intentStopped(IntentStop)

    /// The `outcome` of the answer.
    var name: String {
        switch self {
        case .ended(let end): String(describing: end)
        case .unknown: "unknown"
        case .intentStopped(let stop): stop.outcome
        }
    }
}

/// The root's notes of the operations the `identity` line started, the recovery keys their sheets showed and how they
/// ended, one JSON line each in `host-recovery-keys.jsonl`, oldest first: a start `{"user", "account", "operation",
/// "kind", "recoveryKey", "key"}` (the last two `null` for an operation that makes no key) and an end `{"operation",
/// "outcome"}` once a line saw the journal end. Only the account's owner writes them, and every write is one whole line,
/// so the hosts of one root read each other's notes.
struct RecoveryKeyNotes: Sendable {
    /// The file.
    let file: URL

    /// Serializes this process's appends.
    private static let appending = Mutex(())

    /// Notes the start of `noted`.
    func append(_ noted: NotedOperation) throws(ControlFailure) {
        try write(noted.json)
    }

    /// Notes how `operation` ended.
    func recordEnd(of operation: IntentID, _ end: OperationEndReading) throws(ControlFailure) {
        try write(
            JSONObject(members: [
                JSONObject.Member(key: "operation", value: .string(operation.description)), JSONObject.Member(key: "outcome", value: .string(end.name)),
            ]))
    }

    /// The account's last noted operation.
    func last(of account: AccountKey) throws(ControlFailure) -> NotedOperation? {
        try all().compactMap(\.started).last { $0.account == account }
    }

    /// The keys of `user`'s operations that ended `succeeded`, newest first.
    func keys(of user: UserId) throws(ControlFailure) -> [NotedKeyText] {
        let lines = try all()
        let succeeded = Set(lines.compactMap(\.succeeded))
        return lines.compactMap(\.started).reversed().compactMap { noted in
            guard noted.user == user, succeeded.contains(noted.operation), case .noted(let key) = noted.key else {
                return nil
            }
            return key
        }
    }

    /// Appends one line.
    private func write(_ object: JSONObject) throws(ControlFailure) {
        let line = Data(JSONValue.object(object).encoded() + [UInt8(ascii: "\n")])
        do {
            try Self.appending.withLock { _ in
                if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                    try Data().write(to: file)
                }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            }
        } catch {
            throw .hostFailure("the recovery key notes could not be written: \(error)")
        }
    }

    /// Every line, oldest first.
    private func all() throws(ControlFailure) -> [NoteLine] {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return []
        }
        let text: String
        do {
            text = try String(contentsOf: file, encoding: .utf8)
        } catch {
            throw .hostFailure("the recovery key notes could not be read: \(error)")
        }
        return try text.split(separator: "\n").map { line throws(ControlFailure) in try NoteLine(String(line)) }
    }
}

/// One line of the notes.
private enum NoteLine {
    /// An operation started.
    case started(NotedOperation)
    /// An operation ended with this outcome.
    case ended(IntentID, String)

    /// The line of `text`: an end when it has an `outcome`.
    init(_ text: String) throws(ControlFailure) {
        guard let root = try? JSONDocument.parse(Array(text.utf8)).root, let outcome = try? root.decode(String.self, at: "outcome") else {
            self = .started(try NotedOperation(line: text))
            return
        }
        guard let operation = try? root.decode(String.self, at: "operation"), let bytes = Hexadecimal.decode(operation, allowingUppercase: true),
            let id = try? IntentID(bytes: bytes)
        else {
            throw .hostFailure("an end note names no operation")
        }
        self = .ended(id, outcome)
    }

    /// The started operation, for a start line.
    var started: NotedOperation? {
        guard case .started(let noted) = self else {
            return nil
        }
        return noted
    }

    /// The operation, for an end line whose outcome is `succeeded`.
    var succeeded: IntentID? {
        guard case .ended(let operation, "succeeded") = self else {
            return nil
        }
        return operation
    }
}

/// One noted operation.
struct NotedOperation: Sendable {
    /// The user.
    let user: UserId
    /// The account (device) it ran in.
    let account: AccountKey
    /// The operation's ID.
    let operation: IntentID
    /// The operation.
    let kind: IdentityLineOperation
    /// The key its sheet showed.
    let key: NotedKey

    /// A note from its parts.
    init(user: UserId, account: AccountKey, operation: IntentID, kind: IdentityLineOperation, key: NotedKey) {
        self.user = user
        self.account = account
        self.operation = operation
        self.kind = kind
        self.key = key
    }

    /// The note of one line.
    init(line: String) throws(ControlFailure) {
        do {
            let root = try JSONDocument.parse(Array(line.utf8)).root
            user = try root.decode(UserId.self, at: "user")
            account = try root.decode(AccountKey.self, at: "account")
            guard let bytes = Hexadecimal.decode(try root.decode(String.self, at: "operation"), allowingUppercase: true) else {
                throw ControlFailure.hostFailure("a noted operation ID is not hex")
            }
            operation = try IntentID(bytes: bytes)
            guard let noted = IdentityLineOperation(rawValue: try root.decode(String.self, at: "kind")) else {
                throw ControlFailure.hostFailure("a noted operation has an unknown kind")
            }
            kind = noted
            if let recovery = try? root.decode(String.self, at: "recoveryKey"), let base64 = try? root.decode(String.self, at: "key") {
                key = .noted(NotedKeyText(recoveryKey: recovery, base64: base64))
            } else {
                key = .notShown
            }
        } catch let failure as ControlFailure {
            throw failure
        } catch {
            throw .hostFailure("a recovery key note is malformed: \(error)")
        }
    }

    /// The line's JSON.
    var json: JSONObject {
        var object = JSONObject(members: [
            JSONObject.Member(key: "user", value: .string(user.rawValue)), JSONObject.Member(key: "account", value: .string(account.rawValue)),
            JSONObject.Member(key: "operation", value: .string(operation.description)), JSONObject.Member(key: "kind", value: .string(kind.rawValue)),
        ])
        switch key {
        case .noted(let text):
            object["recoveryKey"] = .string(text.recoveryKey)
            object["key"] = .string(text.base64)
        case .notShown:
            object["recoveryKey"] = .null
            object["key"] = .null
        }
        return object
    }
}

/// The key an operation's sheet showed, if it showed one.
enum NotedKey: Sendable {
    /// No key: the operation makes none.
    case notShown
    /// This key.
    case noted(NotedKeyText)

    /// The note of a prepared operation's recovery key.
    init(_ recovery: RecoveryKeyText?) throws(ControlFailure) {
        guard let recovery else {
            self = .notShown
            return
        }
        let key: SecretStorageKey
        do {
            key = try SecretStorageKey(recoveryKey: recovery)
        } catch {
            throw .hostFailure("the shown recovery key does not decode: \(error)")
        }
        self = .noted(NotedKeyText(recoveryKey: recovery.revealForRecovery(), base64: key.secret.withSecretBytes { Base64.encode($0) }))
    }
}

/// A noted key in both spellings.
struct NotedKeyText: Sendable {
    /// As the sheet showed it (EI 1.25's recovery key).
    let recoveryKey: String
    /// The raw key, unpadded Base64, as EI's checker takes it.
    let base64: String
}
