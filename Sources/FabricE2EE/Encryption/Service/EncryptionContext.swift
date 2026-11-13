package import FabricCore

/// What the encryption service and its share completion read and share (EI 1.17, 1.18): this device, DC's
/// room facts, the sharing policy, the homeserver's clock, the bounds of the waits and the in-memory record of
/// those waits.
///
/// The service and `CompleteSharesKind` are built from one context, so a claim issued by one is seen by the
/// other and a device is not claimed twice within the hour (EI 1.15).
///
/// ```swift
/// let context = EncryptionContext(
///     device: own, facts: roomFacts, policy: StoredSharingPolicy(), homeserverClock: clock, time: time
/// )
/// try kinds.register(CompleteSharesKind(context: context, creator: IntentCreator(kinds: kinds)))
/// let service = EncryptionService(context: context, creator: IntentCreator(kinds: kinds))
/// ```
package struct EncryptionContext: Sendable {
    /// This device.
    package let device: OwnDevice
    /// DC's room facts.
    let facts: any RoomFactsSource
    /// The account's sharing policy.
    let policy: any SharingPolicySource
    /// The homeserver's clock.
    let homeserverClock: any HomeserverClock
    /// How long the bounded waits last.
    let bounds: ShareBounds
    /// The waits, claims and deferred notices of this process.
    let waits: ShareWaitRegistry
    /// The outbound sessions created while the Mac's clock stood in for the homeserver's (`SessionAging`).
    let standIns: StandInSessions
    /// The process's time online so far (`ProcessConditions.onlineTime`), which the bounds of the waits for the server
    /// count; nil where nobody follows the path, when all time counts.
    let onlineTime: @Sendable () -> Duration?

    /// A context for `device` reading `facts` and applying `policy` (every composition names its policy source, so no
    /// production path can leave out the stored setting), with bounds measured on `time`'s continuous clock; the waits
    /// for the server count only `onlineTime` when the composition gives the process's.
    package init(
        device: OwnDevice, facts: any RoomFactsSource, policy: any SharingPolicySource,
        homeserverClock: any HomeserverClock, time: TimeSource, bounds: ShareBounds = .standard,
        onlineTime: @escaping @Sendable () -> Duration? = { nil }
    ) {
        self.onlineTime = onlineTime
        self.device = device
        self.facts = facts
        self.policy = policy
        self.homeserverClock = homeserverClock
        self.bounds = bounds
        waits = ShareWaitRegistry(clock: .continuous(of: time))
        standIns = StandInSessions(clock: .continuous(of: time))
    }
}

/// How long a send waits before it goes on without what it waits for (EI 1.17, C31). After the device-list and Olm
/// bounds, users with a stale list are shared with their known devices, users with no list and devices without a
/// session get an `m.no_olm` notice and their key later, so only they wait for a slow server. The waits for the server's
/// time and for the identity gate cannot be gone around: after their bound the send fails, shown as not sent with its
/// reason and Try Again (`SharePreparation.failed`).
package struct ShareBounds: Sendable, Equatable {
    /// The bound of `deviceListsQuerying`.
    package let deviceLists: Duration
    /// The bound of `olmSessionsClaiming`.
    package let olmSessions: Duration
    /// The bound of `homeserverTimeUnknown`: no answer at all from the server.
    package let serverTime: Duration
    /// The bound of `gateUnconfirmed`: the identity gate's marker read and write-back not answered.
    package let identityGate: Duration

    /// Bounds from their parts; the two that end in a failure are `answerBound` unless a test sets them.
    package init(
        deviceLists: Duration, olmSessions: Duration, serverTime: Duration = ShareBounds.answerBound,
        identityGate: Duration = ShareBounds.answerBound
    ) {
        self.deviceLists = deviceLists
        self.olmSessions = olmSessions
        self.serverTime = serverTime
        self.identityGate = identityGate
    }

    /// Three minutes of time online: the longest a room send's own retries take to give up when its server does not answer (eight
    /// attempts, 182 s of backoff, `RetryProfile.roomSend`), so an encrypted message is marked not sent within the
    /// spec's recommended five minutes, as a plain one is.
    package static let answerBound = Duration.seconds(180)

    /// Ten seconds each (EI 1.17), the server-side `timeout` of `/keys/query` and `/keys/claim`.
    package static let standard = ShareBounds(deviceLists: .seconds(10), olmSessions: .seconds(10))
}
