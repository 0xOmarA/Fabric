package import FabricAPI
package import FabricCore
package import FabricJSON
internal import FabricStore
package import FabricWork

/// The send state of an outgoing item, persisted in `outgoing.phase` with its detail (DC 12.3, sending mode 6).
///
/// The phase is what the timeline and the "not sent" list render; the queue mechanics (lane order, retry,
/// parking) live on the intent row. `phase` stores the case's code, `failure` the case's detail as compact
/// JSON (the prerequisite, the upload total, the block or the failure) and `progress` the uploaded bytes.
///
/// ```swift
/// switch item.phase {
/// case .waiting(.custodyMirrorWritable): ...   // "waiting for the keychain"
/// case .sent(let event): ...                   // awaiting placement
/// default: ...
/// }
/// ```
package enum OutgoingPhase: Sendable, Equatable {
    /// Recorded; waiting for its turn in the room's queue.
    case queued
    /// Waiting for prerequisites (DC 12.4) with the one currently unmet.
    case waiting(Prerequisite)
    /// Uploading media; bytes done of total (coarse: written when a file starts and ends; live progress comes
    /// from the transfer board under `TransferID.outgoing`, which the window's echo of the item follows).
    case uploading(done: Int64, total: Int64)
    /// Encrypted or frozen; request in flight or about to be.
    case sending
    /// The server returned this event ID; awaiting placement (DC 12.6).
    case sent(EventId)
    /// Needs the user: policy or size (C69, C91).
    case blocked(SendBlock)
    /// Definitive failure with the reason; retry offered when meaningful.
    case failed(SendFailure)
    /// The user cancelled the item after a file of it had reached the server, or may have: the message was never sent,
    /// and the row stays as the window's notice of what the server kept until the user dismisses it
    /// (`QueueEditing.cancel`). It has no intent: nothing of it runs any more.
    case withdrawn(LeftUpload)
}

/// What the server kept of an item the user cancelled too late to stop its upload (`OutgoingPhase.withdrawn`). The
/// content repository has no endpoint a client may delete media with, so the app says so rather than pretending the
/// cancel undid it.
package struct LeftUpload: Sendable, Hashable, JSONCodable {
    /// Which part reached the server, and how sure the app is.
    package let reach: UploadReach
    /// Whether what reached it is ciphertext whose key was never sent.
    package let protection: LeftProtection

    /// A record from its parts.
    package init(reach: UploadReach, protection: LeftProtection) {
        self.reach = reach
        self.protection = protection
    }

    /// Decodes `{"reach", "protection"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let reach = UploadReach(rawValue: try json.decode(String.self, at: "reach")),
            let protection = LeftProtection(rawValue: try json.decode(String.self, at: "protection"))
        else {
            throw SendText.violation("sync.send.leftUpload")
        }
        self.reach = reach
        self.protection = protection
    }

    /// Encodes `{"reach", "protection"}`.
    package func jsonValue() -> JSONValue {
        ["reach": .string(reach.rawValue), "protection": .string(protection.rawValue)]
    }
}

/// Which part of a cancelled item the server holds.
package enum UploadReach: String, Sendable, Hashable {
    /// The server answered the file's upload: it holds the file.
    case file
    /// Every byte of the file was handed to the connection and the server had not answered when the request was
    /// closed: it may hold the file, and nothing the client can ask tells.
    case possiblyFile
    /// The server holds the thumbnail (a smaller copy of the picture or the video's first frame); the file's upload was
    /// stopped in time.
    case previewOnly
}

/// What the server can do with a part it kept.
package enum LeftProtection: String, Sendable, Hashable {
    /// Ciphertext of an encrypted room: its key lives only in the event, which was never sent.
    case encrypted
    /// The file as it is (a room confirmed unencrypted): readable by whoever learns its address, which no event gave.
    case readable
}

/// What a waiting send needs (DC 12.3).
package enum Prerequisite: Sendable, Hashable, JSONCodable {
    /// The user's own join must be observed in the store.
    case ownJoinObserved
    /// The room's encryption state must be known (state fetch in progress).
    case encryptionKnown
    /// Membership must be complete for recipient computation (member fetch in progress).
    case completeMembership
    /// A target outgoing item must be sent first.
    case targetSent(TransactionId)
    /// Key shares to recipients must finish (EI): device lists queried, Olm sessions claimed.
    case keyShares
    /// The server must answer once, which tells its time (EI's `homeserverTimeUnknown`).
    case serverAnswer
    /// The identity gate must confirm this Mac's store (EI 1.7, `gateUnconfirmed`).
    case identityCheck
    /// EI's custody mirror must be writable (EI 1.7): an encrypted send waits here, unfrozen and editable,
    /// while the login keychain is locked.
    case custodyMirrorWritable

    /// Decodes `{"need": "<case>"}`, with `"target"` for `targetSent`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "need") {
        case "ownJoinObserved": self = .ownJoinObserved
        case "encryptionKnown": self = .encryptionKnown
        case "completeMembership": self = .completeMembership
        case "targetSent": self = .targetSent(try json.decode(TransactionId.self, at: "target"))
        case "keyShares": self = .keyShares
        case "serverAnswer": self = .serverAnswer
        case "identityCheck": self = .identityCheck
        case "custodyMirrorWritable": self = .custodyMirrorWritable
        default: throw SendText.violation("sync.send.prerequisite")
        }
    }

    /// Encodes `{"need": "<case>"}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .ownJoinObserved: ["need": "ownJoinObserved"]
        case .encryptionKnown: ["need": "encryptionKnown"]
        case .completeMembership: ["need": "completeMembership"]
        case .targetSent(let target): ["need": "targetSent", "target": target.jsonValue()]
        case .keyShares: ["need": "keyShares"]
        case .serverAnswer: ["need": "serverAnswer"]
        case .identityCheck: ["need": "identityCheck"]
        case .custodyMirrorWritable: ["need": "custodyMirrorWritable"]
        }
    }
}

/// Why a send needs the user before it can go out (DC 12.3 `blocked`).
package enum SendBlock: Sendable, Hashable, JSONCodable {
    /// The encoded content plus envelope reaches 65,536 bytes (DC 12.4 `prepare`).
    case contentTooLarge(bytes: Int64)
    /// A file is larger than the server's `m.upload.size` (C91); nothing was transferred.
    case fileTooLarge(limit: Int64)
    /// The trust policy blocks the send until the user acts (C69).
    case trustPolicy

    /// Decodes `{"block": "<case>", ...}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "block") {
        case "contentTooLarge": self = .contentTooLarge(bytes: try json.decode(Int64.self, at: "bytes"))
        case "fileTooLarge": self = .fileTooLarge(limit: try json.decode(Int64.self, at: "limit"))
        case "trustPolicy": self = .trustPolicy
        default: throw SendText.violation("sync.send.block")
        }
    }

    /// Encodes `{"block": "<case>", ...}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .contentTooLarge(let bytes): ["block": "contentTooLarge", "bytes": .number(JSONNumber(bytes))]
        case .fileTooLarge(let limit): ["block": "fileTooLarge", "limit": .number(JSONNumber(limit))]
        case .trustPolicy: ["block": "trustPolicy"]
        }
    }
}

/// Why a send failed for good (DC 12.3 `failed`).
///
/// A room or call send's definitive failure writes it from the intent's terminal reason (`SendFailure.of(_:)`), unless
/// a local step already wrote a more specific one.
///
/// A refusal for a limit keeps what the error said (CR-W6-16), so a message, an upload or a media ID the server
/// refused shows the limit's link or contact after a restart: it is stored as `rejected` with its code and the error's
/// own members beside it (`info_uri` and `can_upgrade`, or `admin_contact` and `error`), which a row written before
/// those members existed still decodes from.
package enum SendFailure: Sendable, Hashable, JSONCodable {
    /// The server rejected the request with this code.
    case rejected(ErrorCode)
    /// The server refused it for a limit of the account (`M_USER_LIMIT_EXCEEDED`).
    case userLimited(UserLimit)
    /// The server refused it for a limit on its resources (`M_RESOURCE_LIMIT_EXCEEDED`).
    case resourceLimited(ResourceLimit)
    /// The server kept failing (errors, no answer) until the room-send retry profile gave up after its bounded backoff
    /// (`RetryProfile.roomSend`, `instant_messaging.md` "Recommendations when sending messages"): the message is unsent
    /// and the user may send it again.
    case noAnswer
    /// An encrypted send never left this Mac: no answer of the server told its time within the bound (EI's
    /// `ShareFailure.serverNotAnswering`). The user may send it again.
    case serverNotAnswering
    /// An encrypted send never left this Mac: the identity gate did not confirm this Mac's store within the bound
    /// (EI's `ShareFailure.identityUnconfirmed`). The user may send it again.
    case identityUnconfirmed
    /// The room is encrypted with an algorithm Fabric does not implement: never sent in clear (C62).
    case encryptionUnsupported(algorithm: String)
    /// The user is not (or no longer) a member who may send in the room.
    case notJoined
    /// A staged file of the item is missing or does not match its recorded hash.
    case attachmentUnreadable
    /// The outgoing item this one relates to was cancelled before it was sent.
    case targetGone
    /// A Fabric bug stopped it.
    case localFault
    /// It was held while turning the room's encryption on failed, and the person chose to keep the room unencrypted
    /// (DC 9.4, Keep Unencrypted): it never left, and it goes only if the person sends it again, told first that the
    /// conversation is not encrypted.
    case keptUnencrypted
    /// The room is encrypted and the message could not be encrypted: the last check before a send refused its bytes in
    /// clear (`ClearSendGuard`), and the send is not planned again by itself. The person may try again.
    case couldNotEncrypt

    /// The failure an intent's terminal reason means for its item: a rejection keeps the server's code, a give-up is
    /// `noAnswer`, anything else (a local fault, a cancel that raced the failure, or an account operation's
    /// `notPermittedByServer`, which no send step produces) is a fault on this Mac.
    package static func of(_ reason: TerminalReason) -> SendFailure {
        switch reason {
        case .rejected(let code): .rejected(code)
        case .gaveUp: .noAnswer
        case .localFault, .cancelled, .concurrentEditing, .preconditionFailed, .notPermittedByServer, .notConfirmed: .localFault
        }
    }

    /// Decodes `{"failure": "<case>", ...}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "failure") {
        case "rejected": self = Self.rejection(code: try json.decode(ErrorCode.self, at: "code"), members: json)
        case "noAnswer": self = .noAnswer
        case "serverNotAnswering": self = .serverNotAnswering
        case "identityUnconfirmed": self = .identityUnconfirmed
        case "encryptionUnsupported": self = .encryptionUnsupported(algorithm: try json.decode(String.self, at: "algorithm"))
        case "notJoined": self = .notJoined
        case "attachmentUnreadable": self = .attachmentUnreadable
        case "targetGone": self = .targetGone
        case "localFault": self = .localFault
        case "keptUnencrypted": self = .keptUnencrypted
        case "couldNotEncrypt": self = .couldNotEncrypt
        default: throw SendText.violation("sync.send.failure")
        }
    }

    /// Encodes `{"failure": "<case>", ...}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .rejected(let code): ["failure": "rejected", "code": code.jsonValue()]
        case .userLimited(let limit): Self.rejection(Self.userLimitCode, members: limit.jsonMembers)
        case .resourceLimited(let limit): Self.rejection(Self.resourceLimitCode, members: limit.jsonMembers)
        case .noAnswer: ["failure": "noAnswer"]
        case .serverNotAnswering: ["failure": "serverNotAnswering"]
        case .identityUnconfirmed: ["failure": "identityUnconfirmed"]
        case .encryptionUnsupported(let algorithm): ["failure": "encryptionUnsupported", "algorithm": .string(algorithm)]
        case .notJoined: ["failure": "notJoined"]
        case .attachmentUnreadable: ["failure": "attachmentUnreadable"]
        case .targetGone: ["failure": "targetGone"]
        case .localFault: ["failure": "localFault"]
        case .keptUnencrypted: ["failure": "keptUnencrypted"]
        case .couldNotEncrypt: ["failure": "couldNotEncrypt"]
        }
    }
}

/// The stored form of a server's refusal.
extension SendFailure {
    /// `M_USER_LIMIT_EXCEEDED`.
    static let userLimitCode = "M_USER_LIMIT_EXCEEDED"
    /// `M_RESOURCE_LIMIT_EXCEEDED`.
    static let resourceLimitCode = "M_RESOURCE_LIMIT_EXCEEDED"

    /// The failure a definitive refusal of the send stands for when its error carries a limit the user must see; none
    /// for any other refusal, which the intent's terminal reason keeps (CR-W6-16).
    package init?(limitOf failure: NetworkFailure) {
        switch failure {
        case .rejected(.userLimitExceeded(let limit), _): self = .userLimited(limit)
        case .rejected(.resourceLimitExceeded(let limit), _): self = .resourceLimited(limit)
        default: return nil
        }
    }

    /// A stored `rejected` failure: a limit's code reads its members, any other code is the bare refusal.
    fileprivate static func rejection(code: ErrorCode, members: JSONView) -> SendFailure {
        switch code.rawValue {
        case userLimitCode: .userLimited(UserLimit(members: members))
        case resourceLimitCode: .resourceLimited(ResourceLimit(members: members))
        default: .rejected(code)
        }
    }

    /// `{"failure": "rejected", "code": <code>, <members>}`.
    fileprivate static func rejection(_ code: String, members: [JSONObject.Member]) -> JSONValue {
        .object(JSONObject(members: [JSONObject.Member(key: "failure", value: "rejected"), JSONObject.Member(key: "code", value: .string(code))] + members))
    }
}

/// The columns one phase occupies: `phase`, `progress`, `failure` (the detail) and `event_nid`'s event.
struct PhaseColumns: Sendable, Equatable {
    /// The code.
    let code: OutgoingPhaseCode
    /// Uploaded bytes, present iff uploading.
    let progress: Int64?
    /// The detail as compact JSON text: the prerequisite, the upload total, the block or the failure.
    let detail: String?
    /// The event, present iff sent.
    let event: EventId?

    /// The columns of `phase`.
    init(_ phase: OutgoingPhase) {
        switch phase {
        case .queued:
            self.init(code: .queued, progress: nil, detail: nil, event: nil)
        case .waiting(let prerequisite):
            self.init(code: .waiting, progress: nil, detail: SendText.compact(prerequisite.jsonValue()), event: nil)
        case .uploading(let done, let total):
            self.init(code: .uploading, progress: done, detail: SendText.compact(["total": .number(JSONNumber(total))]), event: nil)
        case .sending:
            self.init(code: .sending, progress: nil, detail: nil, event: nil)
        case .sent(let event):
            self.init(code: .sent, progress: nil, detail: nil, event: event)
        case .blocked(let block):
            self.init(code: .blocked, progress: nil, detail: SendText.compact(block.jsonValue()), event: nil)
        case .failed(let failure):
            self.init(code: .failed, progress: nil, detail: SendText.compact(failure.jsonValue()), event: nil)
        case .withdrawn(let left):
            self.init(code: .withdrawn, progress: nil, detail: SendText.compact(left.jsonValue()), event: nil)
        }
    }

    /// Columns from their parts.
    init(code: OutgoingPhaseCode, progress: Int64?, detail: String?, event: EventId?) {
        self.code = code
        self.progress = progress
        self.detail = detail
        self.event = event
    }

    /// The phase these columns hold; a detail that does not decode is a corrupt row.
    func phase() throws(StoreFailure) -> OutgoingPhase {
        do throws(JSONDecodingError) {
            switch code {
            case .queued: return .queued
            case .waiting: return .waiting(try Prerequisite(json: try Self.detailView(detail)))
            case .uploading:
                return .uploading(done: progress ?? 0, total: try Self.detailView(detail).decode(Int64.self, at: "total"))
            case .sending: return .sending
            case .sent:
                guard let event else {
                    throw SendText.violation("sync.send.sentWithoutEvent")
                }
                return .sent(event)
            case .blocked: return .blocked(try SendBlock(json: try Self.detailView(detail)))
            case .failed: return .failed(try SendFailure(json: try Self.detailView(detail)))
            case .withdrawn: return .withdrawn(try LeftUpload(json: try Self.detailView(detail)))
            }
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "outgoing.failure", defect: .undecodableJSON))
        }
    }

    /// The root of a stored detail.
    private static func detailView(_ text: String?) throws(JSONDecodingError) -> JSONView {
        guard let text, let document = try? JSONDocument.parse(Array(text.utf8)) else {
            throw SendText.violation("sync.send.detail")
        }
        return document.root
    }
}

/// Small JSON helpers shared by the send pipeline's payloads and rows.
enum SendText {
    /// A constraint violation with a stable rule name.
    static func violation(_ rule: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: rule)))
    }

    /// The compact text of `value`.
    static func compact(_ value: JSONValue) -> String {
        String(decoding: value.encoded(), as: UTF8.self)
    }

    /// The member `key` decoded as `T`, `nil` when the key is absent or `null` (the payloads write `null` for an
    /// absent value).
    static func nullable<T: JSONDecodable>(_ type: T.Type, at key: JSONKey, of json: JSONView) throws(JSONDecodingError) -> T? {
        guard let value = json[key], !value.isNull else {
            return nil
        }
        return try json.decode(type, at: key)
    }
}
