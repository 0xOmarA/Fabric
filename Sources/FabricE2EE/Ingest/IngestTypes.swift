package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// What `CryptoIngest` needs to know about the sync response a segment belongs to (EI 1.13, 1.14, 1.16).
///
/// ```swift
/// let context = IngestContext(segment: segment, serverTime: received.serverDate, toDeviceCount: head.toDevice.count)
/// ```
package struct IngestContext: Sendable, Equatable {
    /// How the request relates to the stored stream: a restart without `since` changes device tracking.
    package let continuity: SyncContinuity
    /// The response's `next_batch`, the end of the `/keys/changes` gap after a restart.
    package let nextBatch: SyncToken
    /// The store's commit when the request was issued: counts from a request issued before the last upload
    /// response committed are ignored (EI 1.13).
    package let issuedAtCommit: CommitSeq
    /// The homeserver's time of the response (its `Date` header), the only source of persisted instants here
    /// (EI E9): never derived from event timestamps.
    package let serverTime: Knowledge<ServerInstant>
    /// To-device events the whole response carried; fewer than 100 means the backlog is drained (EI 1.13).
    package let toDeviceCount: Int

    /// A context from its parts.
    package init(
        continuity: SyncContinuity, nextBatch: SyncToken, issuedAtCommit: CommitSeq, serverTime: Knowledge<ServerInstant>,
        toDeviceCount: Int
    ) {
        self.continuity = continuity
        self.nextBatch = nextBatch
        self.issuedAtCommit = issuedAtCommit
        self.serverTime = serverTime
        self.toDeviceCount = toDeviceCount
    }

    /// The context of `segment`, whose response arrived at `serverTime` with `toDeviceCount` to-device events.
    package init(segment: NormalizedSegment, serverTime: Knowledge<ServerInstant>, toDeviceCount: Int) {
        self.init(
            continuity: segment.continuity, nextBatch: segment.nextBatch, issuedAtCommit: segment.issuedAtCommit,
            serverTime: serverTime, toDeviceCount: toDeviceCount)
    }
}

/// What `applyToDevice` did with one batch of to-device events, for the per-batch log (EI 1.32) and tests.
package struct ToDeviceSummary: Sendable, Equatable {
    /// Olm messages decrypted and accepted.
    package var decrypted = 0
    /// Olm messages already seen (re-delivery), skipped before decryption.
    package var duplicates = 0
    /// Olm messages no session could decrypt (channel repair considered).
    package var undecryptable = 0
    /// Olm messages without a ciphertext for this device.
    package var notForThisDevice = 0
    /// Events refused: malformed, failing the payload checks, or of an algorithm not allowed here.
    package var discarded = 0
    /// Plaintext events handled.
    package var plaintext = 0
    /// Room keys stored or improved.
    package var roomKeys = 0
    /// Forwarded keys accepted that stored, improved or authenticated a session.
    package var forwardedKeys = 0
    /// Withheld notices recorded.
    package var withheldNotices = 0
    /// Events whose type nothing here handles.
    package var ignored = 0
    /// The waiting events of the delivered sessions decrypted inline or deferred (EI 1.20).
    package var lateKeys = LateKeySummary()

    /// Whether any count the batch's log line reports is not zero.
    var reportsAnything: Bool {
        [decrypted, duplicates, undecryptable, discarded, plaintext, roomKeys, forwardedKeys, withheldNotices].contains { $0 != 0 }
    }

    /// An empty summary.
    package init() {}

    /// Counts one withheld notice.
    mutating func count(_ outcome: WithheldOutcome) {
        switch outcome {
        case .recorded: withheldNotices += 1
        case .noSession: ignored += 1
        case .malformed, .ignored: discarded += 1
        }
    }
}

/// The membership changes of one room (or one state part of an oversized room) that matter to EI (EI 1.14,
/// S5): who started or stopped being a member, and the room's encryption as the batch left it.
///
/// ```swift
/// let changes = MembershipChanges(encryption: .encrypted, transitions: [MembershipTransition(user: bob, before: .absent, after: .present(.join))], timeline: .continuous)
/// try ingest.applyMembershipChanges(changes, room: room, in: &txn)
/// ```
package struct MembershipChanges: Sendable, Equatable {
    /// The room's encryption, from its non-member state (applied before any member event, DC 6.4).
    package let encryption: RoomEncryptionKnowledge
    /// Members whose indexed membership changed, in application order, then the departures only the timeline of a
    /// `state_after` that lags it carries, which leave the index as the block wrote it (DC 6.10).
    package let transitions: [MembershipTransition]
    /// Whether the room's timeline in this batch was limited (S5: then any non-join membership rotates).
    package let timeline: TimelineContinuity

    /// Changes from their parts.
    package init(encryption: RoomEncryptionKnowledge, transitions: [MembershipTransition], timeline: TimelineContinuity) {
        self.encryption = encryption
        self.transitions = transitions
        self.timeline = timeline
    }
}

/// What Fabric knows about a room's encryption when its members change.
package enum RoomEncryptionKnowledge: Sendable, Equatable {
    /// `m.room.encryption` is set.
    case encrypted
    /// Confirmed unencrypted.
    case unencrypted
    /// Not known yet: treated as encrypted for tracking, so no device list is missed (EI 1.14).
    case unknown
}

/// One member's membership before and after a batch.
package struct MembershipTransition: Sendable, Equatable {
    /// The member.
    package let user: UserId
    /// Before.
    package let before: MemberPresence
    /// After.
    package let after: MemberPresence

    /// A transition from its parts.
    package init(user: UserId, before: MemberPresence, after: MemberPresence) {
        self.user = user
        self.before = before
        self.after = after
    }
}

/// A member's indexed membership.
package enum MemberPresence: Sendable, Equatable {
    /// No member event, or one that reads as absent.
    case absent
    /// The membership the current member event states.
    case present(Membership)

    /// Whether the user receives the room's keys: joined or invited.
    var receivesKeys: Bool {
        switch self {
        case .present(.join), .present(.invite): true
        case .absent, .present(.knock), .present(.leave), .present(.ban), .present(.unknown): false
        }
    }
}

/// Whether a room's timeline in a batch had a gap before it.
package enum TimelineContinuity: Sendable, Equatable {
    /// No gap.
    case continuous
    /// `limited: true`: events may be missing before it.
    case limited
}

/// A to-device event that reached a consumer, in plaintext or decrypted from Olm.
package struct IngestedToDevice: Sendable, Equatable {
    /// The (inner) event type.
    package let type: EventType
    /// The sender.
    package let sender: UserId
    /// The content.
    package let content: JSONValue
    /// How it arrived.
    package let channel: ToDeviceChannel
}

/// How a to-device event arrived.
package enum ToDeviceChannel: Sendable, Equatable {
    /// Unencrypted.
    case plaintext
    /// Olm-encrypted from the device this evidence names.
    case olm(SenderEvidence)
}

/// Handles to-device event types beyond the ones `CryptoIngest` handles itself (key forwarding, withheld
/// notices, secrets, verification, history bundles), inside the batch transaction. Later packages register
/// theirs with `CryptoIngest`; an event no consumer handles is ignored and logged at `debug` (EI 1.16).
package protocol ToDeviceConsumer: Sendable {
    /// The event types handled.
    var eventTypes: Set<String> { get }
    /// Applies one event.
    func consume(_ event: IngestedToDevice, in txn: inout WriteTransaction) throws(StoreFailure)
}
