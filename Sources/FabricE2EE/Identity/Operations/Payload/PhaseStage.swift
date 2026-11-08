internal import FabricCore
package import FabricAPI
package import FabricJSON

/// What the current phase of an identity operation has gathered between its requests.
enum PhaseStage: Sendable, Equatable, JSONCodable {
    /// The phase has not been planned yet: its local `plan` step comes next.
    case entering
    /// A check's reads so far (the own-keys read, when the check has one, is always its last).
    case reading(CheckProgress)
    /// The identity upload is due.
    case publishing
    /// A patch group in progress.
    case patching(PatchProgress)
    /// This device's signature upload or its read-back.
    case signing(DeviceSignature)
    /// A backup version request.
    case backup(BackupStep)
    /// Waiting for the backup jobs' rows, or for this device's keys to be published before its signature.
    case waiting

    /// Decodes the tagged form.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw OperationJSON.violation("stage")
        }
        switch (try head.string(), parts.count) {
        case ("entering", 1): self = .entering
        case ("reading", 2): self = .reading(try CheckProgress(json: parts[1]))
        case ("publishing", 1): self = .publishing
        case ("patching", 2): self = .patching(try PatchProgress(json: parts[1]))
        case ("signing", 2): self = .signing(try DeviceSignature(json: parts[1]))
        case ("backup", 2): self = .backup(try BackupStep(json: parts[1]))
        case ("waiting", 1): self = .waiting
        default: throw OperationJSON.violation("stage")
        }
    }

    /// Encodes `[tag, part?]`.
    func jsonValue() -> JSONValue {
        switch self {
        case .entering: ["entering"]
        case .reading(let progress): ["reading", progress.jsonValue()]
        case .publishing: ["publishing"]
        case .patching(let progress): ["patching", progress.jsonValue()]
        case .signing(let signature): ["signing", signature.jsonValue()]
        case .backup(let step): ["backup", step.jsonValue()]
        case .waiting: ["waiting"]
        }
    }
}

/// The reads a check has done so far.
struct CheckProgress: Sendable, Equatable, JSONCodable {
    /// The results in read order; the next read is the one at `results.count`.
    let results: [CheckResult]

    /// Progress from its results.
    init(results: [CheckResult]) {
        self.results = results
    }

    /// Decodes `[result...]`.
    init(json: JSONView) throws(JSONDecodingError) {
        results = try json.elements().map { view throws(JSONDecodingError) in try CheckResult(json: view) }
    }

    /// Encodes `[result...]`.
    func jsonValue() -> JSONValue {
        .array(results.map { $0.jsonValue() })
    }

    /// The progress after one more result.
    func adding(_ result: CheckResult) -> CheckProgress {
        CheckProgress(results: results + [result])
    }
}

/// One read result a check keeps until its decision.
enum CheckResult: Sendable, Equatable, JSONCodable {
    /// A secret-storage document's latest copy.
    case document(DocumentCopy)
    /// The current backup version.
    case version(VersionRead)

    /// Decodes the tagged form.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard parts.count == 2 else {
            throw OperationJSON.violation("checkResult")
        }
        switch try parts[0].string() {
        case "document": self = .document(try DocumentCopy(json: parts[1]))
        case "version": self = .version(try VersionRead(json: parts[1]))
        default: throw OperationJSON.violation("checkResult")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .document(let copy): ["document", copy.jsonValue()]
        case .version(let read): ["version", read.jsonValue()]
        }
    }
}

/// A patch group in progress.
struct PatchProgress: Sendable, Equatable, JSONCodable {
    /// The planned patches, in order.
    let patches: [SecretStoragePatch]
    /// The patch in progress.
    let index: Int
    /// Where that patch stands.
    let document: PatchDocument
    /// Merge rounds another writer overwrote for that patch (at most five, DC 13.2).
    let rounds: Int64

    /// Progress from its parts.
    init(patches: [SecretStoragePatch], index: Int, document: PatchDocument, rounds: Int64) {
        self.patches = patches
        self.index = index
        self.document = document
        self.rounds = rounds
    }

    /// The patch in progress, when the group has one left.
    var current: SecretStoragePatch? {
        patches.indices.contains(index) ? patches[index] : nil
    }

    /// The progress with the current patch at `document`.
    func at(_ document: PatchDocument) -> PatchProgress {
        PatchProgress(patches: patches, index: index, document: document, rounds: rounds)
    }

    /// The progress at the next patch.
    func advanced() -> PatchProgress {
        PatchProgress(patches: patches, index: index + 1, document: .unfetched, rounds: 0)
    }

    /// Decodes `{patches, index, document, rounds}`.
    init(json: JSONView) throws(JSONDecodingError) {
        patches = try json.member("patches").elements().map { view throws(JSONDecodingError) in try SecretStoragePatch(json: view) }
        guard let index = Int(exactly: try json.decode(Int64.self, at: "index")), index >= 0 else {
            throw OperationJSON.violation("patchIndex")
        }
        self.index = index
        document = try json.decode(PatchDocument.self, at: "document")
        rounds = try json.decode(Int64.self, at: "rounds")
    }

    /// Encodes `{patches, index, document, rounds}`.
    func jsonValue() -> JSONValue {
        [
            "patches": .array(patches.map { $0.jsonValue() }), "index": .number(JSONNumber(Int64(index))), "document": document.jsonValue(),
            "rounds": .number(JSONNumber(rounds)),
        ]
    }
}

/// Where one patch stands (DC 13.2).
enum PatchDocument: Sendable, Equatable, JSONCodable {
    /// No copy fetched: `fetch` comes next.
    case unfetched
    /// The latest copy `merge` applies the patch to.
    case fetched(DocumentCopy)
    /// The frozen content `put` sends once and `verify` checks.
    case frozen(DocumentWrite)

    /// Decodes the tagged form.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("unfetched", 1): self = .unfetched
        case ("fetched", 2): self = .fetched(try DocumentCopy(json: parts[1]))
        case ("frozen", 2): self = .frozen(try DocumentWrite(json: parts[1]))
        default: throw OperationJSON.violation("patchDocument")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .unfetched: ["unfetched"]
        case .fetched(let copy): ["fetched", copy.jsonValue()]
        case .frozen(let write): ["frozen", write.jsonValue()]
        }
    }
}

/// This device's signed `device_keys` and the signature a read-back must find.
struct DeviceSignature: Sendable, Equatable, JSONCodable {
    /// The `POST /keys/signatures/upload` body.
    let body: JSONObject
    /// The signing key ID (`ed25519:<self-signing public key>`).
    let signer: String
    /// Read-backs that did not show the signature so far.
    let misses: Int64

    /// A signature from its parts.
    init(body: JSONObject, signer: String, misses: Int64) {
        self.body = body
        self.signer = signer
        self.misses = misses
    }

    /// Decodes `{body, signer, misses}`.
    init(json: JSONView) throws(JSONDecodingError) {
        body = try json.decode(JSONObject.self, at: "body")
        signer = try json.decode(String.self, at: "signer")
        misses = try json.decode(Int64.self, at: "misses")
    }

    /// Encodes `{body, signer, misses}`.
    func jsonValue() -> JSONValue {
        ["body": .object(body), "signer": .string(signer), "misses": .number(JSONNumber(misses))]
    }
}

/// A backup version request in progress.
enum BackupStep: Sendable, Equatable, JSONCodable {
    /// `POST /room_keys/version` with this auth data is due (or, after a lost response, a read to find it).
    case creating(JSONObject)
    /// `DELETE /room_keys/version/{v}` is due.
    case deleting(BackupVersionID)
    /// The trust signature: read the latest auth data first (after this many read-backs that missed it).
    case signingRead(Int64)
    /// The trust signature: `PUT` this auth data to the version (after this many read-backs that missed an earlier
    /// write, so a server that keeps dropping the signature ends the attempts at `OperationRecording.missLimit`).
    case signingWrite(ServerBackupVersion, attempts: Int64)
    /// The trust signature: read back and look for `signer` (after this many read-backs that missed it).
    case signingConfirm(BackupVersionID, signer: String, attempts: Int64)

    /// Decodes the tagged form.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("creating", 2): self = .creating(try JSONObject(json: parts[1]))
        case ("deleting", 2): self = .deleting(try BackupVersionID(json: parts[1]))
        case ("signingRead", 2): self = .signingRead(try parts[1].int64())
        case ("signingWrite", 2): self = .signingWrite(try ServerBackupVersion(json: parts[1]), attempts: 0)
        case ("signingWrite", 3): self = .signingWrite(try ServerBackupVersion(json: parts[1]), attempts: try parts[2].int64())
        case ("signingConfirm", 4):
            self = .signingConfirm(try BackupVersionID(json: parts[1]), signer: try parts[2].string(), attempts: try parts[3].int64())
        default: throw OperationJSON.violation("backupStep")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .creating(let authData): ["creating", .object(authData)]
        case .deleting(let version): ["deleting", version.jsonValue()]
        case .signingRead(let attempts): ["signingRead", .number(JSONNumber(attempts))]
        case .signingWrite(let version, let attempts): ["signingWrite", version.jsonValue(), .number(JSONNumber(attempts))]
        case .signingConfirm(let version, let signer, let attempts):
            ["signingConfirm", version.jsonValue(), .string(signer), .number(JSONNumber(attempts))]
        }
    }
}
