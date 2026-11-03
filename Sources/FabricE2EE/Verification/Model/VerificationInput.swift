package import FabricCore
package import FabricProtocol
package import FabricWork

/// One input of the verification machine: a peer message, a user action, or the outcome of work the flow
/// started (EI 1.24). Key requests and other to-device traffic never become inputs: only events carrying the
/// flow's ID do.
package enum VerificationInput: Sendable, Equatable {
    /// A verification event of the flow from the peer.
    case message(PeerMessage)
    /// The user acted.
    case action(VerificationAction)
    /// These signature uploads are visible in `/keys/query`.
    case signaturesConfirmed([SignatureTarget])
    /// The server refused a signature upload, or it never became visible.
    case signaturesFailed(VerificationFailure)
    /// A requested secret arrived from the verified device, was validated and stored.
    case secretStored(SecretName)
    /// The flow's deadline passed on the homeserver clock.
    case deadlinePassed
    /// One of this device's in-room events of the flow failed for good in DC's send pipeline (CR-W7-9).
    case sendFailed(TerminalReason)
    /// The peer device started another verification attempt while this flow is open (spec: every attempt with that
    /// device is cancelled).
    case repeatedAttempt
    /// A `/keys/query` answer for the peer user was applied, or its server could not answer: the stored list is as
    /// current as this device can make it now.
    case deviceListAnswered
}

/// A verification event as the flow sees it.
package struct PeerMessage: Sendable, Equatable {
    /// The sending user.
    package let sender: UserId
    /// The sending device, when the content names it (`from_device` of request, ready and start).
    package let device: DeviceId?
    /// What the event says.
    package let body: VerificationBody
    /// The canonical JSON of the whole content as received (the start's commitment covers it; duplicates are
    /// recognised by it).
    package let canonicalContent: [UInt8]

    /// A message from its parts.
    package init(sender: UserId, device: DeviceId?, body: VerificationBody, canonicalContent: [UInt8]) {
        self.sender = sender
        self.device = device
        self.body = body
        self.canonicalContent = canonicalContent
    }
}

/// What the user can do with a flow (EI 1.34 commands); the machine never does any of these on its own.
package enum VerificationAction: Sendable, Equatable {
    /// `acceptVerification`: answer a request (or a legacy start).
    case accept
    /// Start SAS in a ready flow.
    case startSas
    /// `confirmSas`: the codes match.
    case confirmSas
    /// `rejectSas`: the codes differ.
    case rejectSas
    /// `cancelVerification` (and declining a request).
    case cancel
    /// `scanQR`: the bytes of a scanned code.
    case scanQR([UInt8])
    /// `confirmQRScanned`: the peer's screen showed a successful scan of our code.
    case confirmQRScanned
    /// `retrySecretTransfer`: ask the verified device for the missing secrets again (no new SAS, C68).
    case retrySecretTransfer
}

/// The result of one transition: the next phase, what to do once it commits, and what changed about the flow.
package struct VerificationTransition: Sendable, Equatable {
    /// The next phase (the same one when the input changed nothing).
    package let phase: VerificationPhase
    /// Work to do after the phase commits, in order.
    package let effects: [VerificationEffect]
    /// The peer device, when the input fixed it.
    package let fixedPeer: FixedPeer?
    /// Whether the input applied, and why not.
    package let disposition: TransitionDisposition
    /// Whether the input counts as progress, which moves the deadline.
    package let progress: FlowProgress

    /// A transition from its parts.
    package init(
        phase: VerificationPhase, effects: [VerificationEffect], fixedPeer: FixedPeer?, disposition: TransitionDisposition,
        progress: FlowProgress
    ) {
        self.phase = phase
        self.effects = effects
        self.fixedPeer = fixedPeer
        self.disposition = disposition
        self.progress = progress
    }
}

/// The peer device and keys an input fixed.
package struct FixedPeer: Sendable, Equatable {
    /// The peer device.
    package let device: DeviceId
    /// The keys fixed with it, when the input started a method.
    package let keys: PinnedKeys?

    /// A fixed peer from its parts.
    package init(device: DeviceId, keys: PinnedKeys?) {
        self.device = device
        self.keys = keys
    }
}

/// Whether an input applied.
package enum TransitionDisposition: Sendable, Equatable {
    /// It changed the phase or produced effects.
    case applied
    /// It was a duplicate of a message the flow already processed.
    case duplicate
    /// It does not apply in this phase (an action on the wrong phase, a message from another device).
    case ignored(IgnoredInput)
}

/// Why an input was ignored.
package enum IgnoredInput: Sendable, Equatable {
    /// The action does not apply in the current phase.
    case notApplicable
    /// The message came from another user or another device than the flow's peer.
    case foreignSender
    /// The flow is terminal.
    case flowClosed
}

/// Whether an input moves the flow's deadline.
package enum FlowProgress: Sendable, Equatable {
    /// The flow progressed: the deadline moves 10 minutes ahead (S9).
    case progressed
    /// No progress: the deadline stays.
    case unchanged
}

/// Work the service does after a transition commits (EI 1.24: effects are executed by intents after the new
/// phase commits).
package enum VerificationEffect: Sendable, Equatable {
    /// Sends a verification event of the flow.
    case send(VerificationBody, to: MessageRecipients)
    /// Uploads these signatures; their confirmation comes back as `signaturesConfirmed`.
    case uploadSignatures([SignatureTarget])
    /// Asks the verified own device for these secrets (`m.secret.request`, upserted by name, C68).
    case requestSecrets([SecretName], from: DeviceId)
    /// Pins the own master key as verified (an own verified device MACed or showed it).
    case verifyOwnMaster(Ed25519Key)
    /// Pins the peer user's master key as verified.
    case verifyPeerMaster(UserId, Ed25519Key)
    /// Re-queries these users' lists, so stored device objects carry the uploaded signatures.
    case refreshDeviceLists([UserId])
}

/// A public Ed25519 key as an effect carries it (bytes, so effects stay plain values).
package struct Ed25519Key: Sendable, Hashable {
    /// The 32 key bytes.
    package let bytes: [UInt8]

    /// A key from its bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// Who a flow event goes to.
package enum MessageRecipients: Sendable, Equatable {
    /// The flow's peer: its fixed device (to-device) or its room (in-room).
    case peer
    /// These devices of the peer user (a to-device fan-out before a device answered).
    case devices([DeviceId])
}

/// The two common shapes of a transition.
extension VerificationTransition {
    /// The phase unchanged with no effects, for an input that does not apply.
    static func ignoring(_ phase: VerificationPhase, _ reason: IgnoredInput) -> VerificationTransition {
        VerificationTransition(phase: phase, effects: [], fixedPeer: nil, disposition: .ignored(reason), progress: .unchanged)
    }

    /// A new phase with effects, counted as progress.
    static func moving(
        to phase: VerificationPhase, _ effects: [VerificationEffect] = [], fixing peer: FixedPeer? = nil
    ) -> VerificationTransition {
        VerificationTransition(phase: phase, effects: effects, fixedPeer: peer, disposition: .applied, progress: .progressed)
    }
}
