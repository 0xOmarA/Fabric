internal import FabricCore
package import FabricJSON
package import FabricStore

/// A command kind's status as any process can read it from committed data (agent access 6.3, CR-W12-50), built by
/// `OperationStatusReader` from the inbox, the import tombstone, the intent header and the kind's registered reading.
package enum KindStatus: Sendable, Hashable {
    /// In the inbox, not imported yet.
    case queued
    /// Imported and running.
    case running(KindProgress)
    /// Waiting for something other than the user, which ends by itself.
    case waiting(WaitReasonName)
    /// Waiting for the user in Fabric (a park, or a record in a state only the user can move).
    case needsUser(NeedsUserReason)
    /// Done; the kind's own success value.
    case succeeded(RegisteredSuccess)
    /// Failed.
    case failed(KindFailure)
    /// Withdrawn before import, or cancelled.
    case cancelled

    /// Whether the status is final.
    package var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .cancelled: true
        case .queued, .running, .waiting, .needsUser: false
        }
    }
}

/// How far a running operation got.
package enum KindProgress: Sendable, Hashable {
    /// The kind does not measure its progress.
    case unmeasured
    /// `done` of `total` units (bytes of an upload, pages of a fill).
    case measured(done: Int64, total: Int64)
}

/// A registered wait reason's wire name (agent access 6.3): an open set, so a new reason changes no tool's schema.
package struct WaitReasonName: Sendable, Hashable {
    /// The owner's turn: the command waits in the inbox or for the next owner.
    package static let forOwner = WaitReasonName("for_owner")
    /// The network: offline, or retrying under the kind's policy.
    package static let forNetwork = WaitReasonName("for_network")
    /// The user, in Fabric.
    package static let forYouInFabric = WaitReasonName("for_you_in_fabric")
    /// Held for the user: it waited for a connection longer than its bound (`ParkReason.noConnection`).
    package static let held = WaitReasonName("held")
    /// The account needs signing in again.
    package static let forSignIn = WaitReasonName("for_sign_in")
    /// The homeserver rate-limited the request.
    package static let rateLimitedByServer = WaitReasonName("rate_limited_by_server")

    /// The wire name, `a-z` and `_`.
    package let rawValue: String

    /// A reason of `rawValue`.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Why an operation waits for the user (agent access 4.7): its wire reason, Fabric's sentence, where the app opens it
/// and how the test host answers it.
package struct NeedsUserReason: Sendable, Hashable {
    /// The wire wait reason (`for_you_in_fabric`, ...).
    package let wait: WaitReasonName
    /// Fabric's sentence, a constant.
    package let sentence: String
    /// Where the app opens it.
    package let destination: NeedsUserDestination
    /// How it is answered.
    package let answer: NeedsUserAnswer

    /// A reason from its parts.
    package init(wait: WaitReasonName, sentence: String, destination: NeedsUserDestination, answer: NeedsUserAnswer) {
        self.wait = wait
        self.sentence = sentence
        self.destination = destination
        self.answer = answer
    }
}

/// Where the app opens a needs-user operation (agent access 4.7).
package enum NeedsUserDestination: Sendable, Hashable {
    /// The sheet the interface shows for the intent's park (UIA, the identity gate, unverified devices).
    case parkedIntent(CommandID)
    /// A record sheet, by its registered name, for this record.
    case record(RecordSheetName, RecordReference)
}

/// The name of a record sheet (agent access 4.7): an open set, each declared by the kind registration that uses it and
/// resolved by the app through `RecordSheets`.
package struct RecordSheetName: Sendable, Hashable {
    /// The name.
    package let rawValue: String

    /// A name.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// The record a record sheet opens (a verification flow, a fixture record), as its kind encodes it.
package struct RecordReference: Sendable, Hashable {
    /// The kind's own encoding.
    package let value: String

    /// A reference.
    package init(_ value: String) {
        self.value = value
    }
}

/// How a needs-user operation is answered (agent access 4.7).
package enum NeedsUserAnswer: Sendable, Hashable {
    /// Through the writer of the park's own sheet (`answerUIA`, the identity gate's, the unverified devices').
    case parkSheet(ParkReason)
    /// Through an engine command of this kind, which the record sheet's confirming control submits.
    case command(CommandKindID)
}

/// A needs-user reason a kind's own reading may return (agent access 4.7), declared in the kind's registration
/// (`RegisteredCommandPayload.needsUserReasons`). The reader passes on only a declared reason and AA-T16 checks every
/// declared one's destination and answer, so each reason the framework routes to a sheet and to `answerNeedsUser` was
/// checked. A declaration names the reason's shape, never its text: its wait reason, what its destination opens and how
/// it is answered; the sentence is the kind's (4.7's "a Fabric sentence template"), so a kind may word it per value. A
/// kind's own parked intent read the shared way needs no declaration: the reader reads that park itself
/// (`KindStatus.parked`).
package enum RegisteredNeedsUser: Sendable, Hashable {
    /// A park's shared reason, as `KindStatus.parked` gives it for a park that waits for the user, for an intent the
    /// kind queued (a direct chat's or a join's first message, whose park sheet opens the send's intent).
    case park
    /// The kind's own reason for a park of its own intent: a wait reason of its own (`fixture_compare`), opened at that
    /// intent and answered through the park sheet's writer.
    case ownPark(OwnParkNeedsUser)
    /// A record the kind drives, in a state only the user can move (a verification flow's emoji).
    case record(RecordNeedsUser)

    /// Whether `reason`, which the kind read for the intent `reading` (its command's own), is one this declaration covers.
    /// `.park`: a park sheet answer for a park that waits for the user, at any parked intent, with that park's shared
    /// wait reason. `.ownPark`: the declared wait reason and park, at `reading` itself. `.record`: the declared wait
    /// reason, sheet and answer kind, for any record.
    package func declares(_ reason: NeedsUserReason, reading: IntentID) -> Bool {
        switch (self, reason.destination, reason.answer) {
        case (.park, .parkedIntent(let intent), .parkSheet(let park)):
            guard case .needsUser(let shared) = KindStatus.parked(park, opening: intent) else {
                return false
            }
            return reason.wait == shared.wait
        case (.ownPark(let own), .parkedIntent(let intent), .parkSheet(let park)):
            return IntentID(intent) == reading && park == own.answer && reason.wait == own.wait
        case (.record(let record), .record(let sheet, _), .command(let answer)):
            return sheet == record.sheet && answer == record.answer && reason.wait == record.wait
        case (.park, _, _), (.ownPark, _, _), (.record, _, _):
            return false
        }
    }
}

/// A kind's own needs-user reason for a park of its own intent, as its kind declares it (agent access 4.7): everything
/// but the intent it opens.
package struct OwnParkNeedsUser: Sendable, Hashable {
    /// The wire wait reason, the kind's own (`fixture_compare`).
    package let wait: WaitReasonName
    /// Fabric's sentence, which the kind may word per value.
    package let sentence: String
    /// The park whose sheet's writer answers it (`answerParkedIntent`).
    package let answer: ParkReason

    /// A declaration from its parts.
    package init(wait: WaitReasonName, sentence: String, answer: ParkReason) {
        self.wait = wait
        self.sentence = sentence
        self.answer = answer
    }

    /// The reason a reading returns for the parked intent of `command`, with the declared sentence.
    package func reason(opening command: CommandID) -> NeedsUserReason {
        NeedsUserReason(wait: wait, sentence: sentence, destination: .parkedIntent(command), answer: .parkSheet(answer))
    }
}

/// A record's needs-user reason as its kind declares it (agent access 4.7): everything but the record it opens.
package struct RecordNeedsUser: Sendable, Hashable {
    /// The wire wait reason.
    package let wait: WaitReasonName
    /// Fabric's sentence, which the kind may word per record.
    package let sentence: String
    /// The record sheet the app opens, which the interface package that builds it registers in `RecordSheets`.
    package let sheet: RecordSheetName
    /// The engine command kind the sheet's confirming control submits.
    package let answer: CommandKindID

    /// A declaration from its parts.
    package init(wait: WaitReasonName, sentence: String, sheet: RecordSheetName, answer: CommandKindID) {
        self.wait = wait
        self.sentence = sentence
        self.sheet = sheet
        self.answer = answer
    }

    /// The reason a reading returns for `record`, with the declared sentence.
    package func reason(for record: RecordReference) -> NeedsUserReason {
        NeedsUserReason(wait: wait, sentence: sentence, destination: .record(sheet, record), answer: .command(answer))
    }
}

/// A kind's success value (agent access 6.3): the kind registers its own `Success` type, so a new success shape edits
/// no shared enum. Opaque here; the payload type that registered it opens it.
package struct RegisteredSuccess: Sendable, Hashable {
    /// The kind that produced it.
    package let kind: CommandKindID
    /// The success value, encoded by the kind's `Success`.
    package let value: JSONValue

    /// A success of `kind` from its value.
    package init<Success: KindSuccess>(kind: CommandKindID, success: Success) {
        self.kind = kind
        value = success.jsonValue()
    }

    /// The value as `Success`; a value another kind registered fails to decode.
    package func decoded<Success: KindSuccess>(as type: Success.Type) throws(JSONDecodingError) -> Success {
        guard let document = try? JSONDocument.parse(value.encoded()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.registeredSuccess.encoding")))
        }
        return try Success(json: document.root)
    }
}

/// A kind's own success value (agent access 6.3): small, read back from committed data, never user text beyond
/// identifiers.
package protocol KindSuccess: Sendable, Equatable, JSONCodable {}

/// Why an operation failed (agent access 6.3).
package enum KindFailure: Sendable, Hashable {
    /// A terminal reason every kind shares.
    case terminal(TerminalReason)
    /// A reason the kind registered.
    case registered(KindFailureReason)
}

/// A failure reason a kind registers (agent access 6.3, 10.3): its wire code, whether a retry may succeed, and Fabric's
/// sentence (facts only, never another person's text).
package struct KindFailureReason: Sendable, Hashable {
    /// The wire code (`not_permitted`, `person_not_in_conversation`).
    package let code: String
    /// Whether a retry may succeed.
    package let retry: RetryAdvice
    /// Fabric's sentence.
    package let sentence: String

    /// A reason from its parts.
    package init(code: String, retry: RetryAdvice, sentence: String) {
        self.code = code
        self.retry = retry
        self.sentence = sentence
    }
}

/// Whether retrying a failed operation may succeed.
package enum RetryAdvice: Sendable, Hashable {
    /// It may.
    case mayRetry
    /// It will fail the same way.
    case final
}
