package import FabricCore
package import FabricE2EE
package import FabricPresentation

/// Records a verification action for the owner to apply (EI 1.34): the UI writes the command into the inbox from
/// any process, and the owner's import changes the flow, so the sheet sees the effect as a new phase.
nonisolated package protocol VerificationActing: Sendable {
    /// Submits `action` for `flow`.
    func submit(_ action: VerificationAction, to flow: FlowID) async -> VerificationSubmission
}

/// Whether a submitted action reached the inbox.
nonisolated package enum VerificationSubmission: Sendable, Equatable {
    /// The command is in the inbox; the owner applies it.
    case accepted
    /// It could not be recorded, for this reason.
    case failed(VerificationSubmissionFailure)
}

/// Why an action could not be recorded.
nonisolated package enum VerificationSubmissionFailure: Sendable, Equatable {
    /// The inbox could not be written.
    case storage(StoreUnavailability)
    /// A fault inside Fabric.
    case internalFault
}

/// The two facts of a flow the sheet needs: which flow it is and which phase it is in.
nonisolated package struct VerificationFlowSnapshot: Sendable, Equatable {
    /// The flow.
    package let id: FlowID
    /// Its phase.
    package let phase: VerificationPhase

    /// A snapshot of `id` in `phase`.
    package init(id: FlowID, phase: VerificationPhase) {
        self.id = id
        self.phase = phase
    }

    /// The snapshot of a flow as the live query reads it.
    package init(_ summary: FlowSummary) {
        self.init(id: summary.id, phase: summary.phase)
    }
}

/// What the sheet says beside the screen of the flow's phase.
nonisolated package enum VerificationNotice: Sendable, Equatable {
    /// The last action could not be recorded.
    case submissionFailed(VerificationSubmissionFailure)
    /// The last action was recorded, but the flow did not move for a while: the other side may be slow or gone.
    case noResponse
}

/// Whether the user has acted on a sheet: a sheet nobody touched may close by itself when its request ends elsewhere,
/// one the user acted on keeps its result (EI 1.24, R033).
nonisolated package enum SheetInteraction: Sendable, Equatable {
    /// No action was recorded from this sheet.
    case untouched
    /// The user pressed one of its buttons.
    case acted
}

/// The sheet's camera, which scans the code the other device shows (ES 1.8.11): closed until the user chooses Scan
/// Their Code, open while the scan view scans with the camera of the sheet's parts, and closed again by the code it saw
/// or by the reason it could not be used.
nonisolated package enum VerificationCamera: Sendable, Equatable {
    /// Not open.
    case closed
    /// Open: the scan view scans while the step offers a scan.
    case scanning
    /// It could not be used, for this reason, which the sheet says.
    case failed(CameraScanFailure)
}

/// The peer identified by the flow before resolving any profile or device name.
nonisolated package enum VerificationPeer: Sendable, Hashable {
    /// Verification of someone else's Matrix identity.
    case person(UserId)
    /// Verification within this account. A broadcast request learns its peer device when it responds.
    case ownDevice(DeviceId?)
}

/// The current display facts for the peer, including the typed peer that they describe.
nonisolated package struct VerificationSubject: Sendable, Equatable {
    /// Whom the protocol is verifying.
    package let peer: VerificationPeer
    /// The display name when the account can read it.
    package let name: String?
    /// The person's picture address, when found.
    package let photo: MxcUri?
    /// Whether this Mac itself needs verification.
    package let verifyingThisMac: Bool

    /// Starts with the facts the flow has and adds a name and picture when they arrive.
    package init(peer: VerificationPeer, name: String? = nil, photo: MxcUri? = nil, verifyingThisMac: Bool = false) {
        self.peer = peer
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.photo = photo
        self.verifyingThisMac = verifyingThisMac
    }

    /// Opens a profile's typed display name at the verification presentation boundary.
    package init(user: UserId, name: UserText?, photo: MxcUri?) {
        self.init(peer: .person(user), name: name?.revealForDisplay(), photo: photo)
    }

    /// The name in C67's subject row.
    package var displayName: String {
        if let name { return name }
        switch peer {
        case .person(let user): return user.rawValue
        case .ownDevice: return "Your other device"
        }
    }

    /// The name as it reads inside a sentence: an own device without a name is "your other device", lower case, so a
    /// line such as "Waiting for your other device to accept…" never capitalises it mid-sentence.
    package var nameInSentence: String {
        if name == nil, case .ownDevice = peer {
            return "your other device"
        }
        return displayName
    }

    /// The full account or device identifier. No device ID is fabricated for a broadcast request.
    package var identifier: String? {
        switch peer {
        case .person(let user): user.rawValue
        case .ownDevice(let device): device?.rawValue
        }
    }

    /// The named C67 window title.
    package var title: String {
        switch peer {
        case .person: "Verify \(displayName)"
        case .ownDevice where verifyingThisMac: "Verify This Mac"
        case .ownDevice: name.map { "Verify “\($0)”" } ?? "Verify Your Other Device"
        }
    }
}

/// What the verification sheet shows.
nonisolated package struct VerificationSheetState: Sendable, Equatable {
    /// The screen of the flow's phase.
    package let step: VerificationStep
    /// The action recorded and not yet reflected by the flow, while its buttons wait.
    package let pending: VerificationAction?
    /// What went wrong with the last action, if anything.
    package let notice: VerificationNotice?
    /// The camera that scans the other device's code.
    package let camera: VerificationCamera
    /// The flow's person or own device; nil in standalone fixtures without identity facts.
    package var subject: VerificationSubject? = nil
}

/// The model of one verification sheet (ES 1.8.11, EI 1.24): shows the screen of the flow's phase, records the user's
/// actions, and keeps every wait bounded.
///
/// The flow's own deadlines end the flow itself (the owner's `VerificationDeadlines` write a typed result), and this
/// model bounds the one wait they do not cover: an action that was recorded but that the flow never reacted to ends as
/// `noResponse` after `responseWait`, so a button never spins forever.
///
/// ```swift
/// let sheet = VerificationSheetModel(flow: VerificationFlowSnapshot(summary), gateway: gateway, languages: Locale.preferredLanguages)
/// sheet.update(VerificationFlowSnapshot(newerSummary))   // from the live query
/// sheet.perform(.confirmSas)
/// ```
package final class VerificationSheetModel: StateModel<VerificationSheetState> {
    /// How long an action may wait for the flow to react.
    package static let responseWait = Duration.seconds(15)

    /// The flow shown.
    private var flow: VerificationFlowSnapshot
    /// Records the actions.
    private let gateway: any VerificationActing
    /// The user's languages, for the names of the emoji.
    private let languages: [String]
    /// Measures the response wait.
    private let clock: OpenedClock
    /// The activity the response wait is counted in.
    private let activity: Activity
    /// The task root of the submissions.
    private let tasks = ModelTasks()
    /// The task root of the response waits, apart from the submissions so that `settled()` waits for a submission and
    /// never for the clock.
    private let waits = ModelTasks()
    /// The number of the action whose wait may still end in `noResponse`.
    private var attempt = 0
    /// Whether the user has acted on this sheet.
    package private(set) var interaction = SheetInteraction.untouched
    /// Asks this account's other devices again, for a flow this device started with them: the ended sheet's Try Again.
    package let restart: (@MainActor () -> Void)?

    /// A sheet for `flow`; `restart`, for a request this device sent to its own devices, asks them again.
    package init(
        flow: VerificationFlowSnapshot, gateway: any VerificationActing, languages: [String], time: TimeSource,
        subject: VerificationSubject? = nil, restart: (@MainActor () -> Void)? = nil
    ) {
        self.flow = flow
        self.gateway = gateway
        self.languages = languages
        self.restart = restart
        clock = .continuous(of: time)
        activity = time.activity
        super.init(VerificationSheetState(step: VerificationStep(phase: flow.phase, languages: languages), pending: nil, notice: nil, camera: .closed, subject: subject))
        settles(on: tasks)
    }

    /// The flow the sheet shows.
    package var flowID: FlowID {
        flow.id
    }

    /// The number of tasks still running (tests and diagnostics): the submission's and the response wait's.
    package var runningTasks: Int {
        tasks.count + waits.count
    }

    /// Shows the newer state of the flow. A changed phase ends the wait of the pending action and clears the notice.
    package func update(_ newer: VerificationFlowSnapshot) {
        let step = VerificationStep(phase: newer.phase, languages: languages)
        let moved = step != state.step
        flow = newer
        if moved {
            attempt += 1
            tasks.cancelAll()
            waits.cancelAll()
        }
        move(
            to: VerificationSheetState(
                step: step, pending: moved ? nil : state.pending, notice: moved ? nil : state.notice, camera: state.camera, subject: state.subject))
    }

    /// The accessible window title also follows the currently known identity.
    package var title: String { state.subject?.title ?? VerificationCopy.title }
    /// The open host follows the title when the form learns who is verifying.
    var titleChanged: ((String) -> Void)?

    /// A late device response replaces the unnamed broadcast target; a profile result can enrich only its current peer.
    package func updateSubject(_ subject: VerificationSubject) {
        let previousTitle = title
        var next = state
        next.subject = subject
        move(to: next)
        if title != previousTitle {
            titleChanged?(title)
        }
    }

    /// Applies a name or photo only if it still describes the peer in the sheet.
    func resolveSubject(_ subject: VerificationSubject) {
        guard !Task.isCancelled, state.subject?.peer == subject.peer else { return }
        updateSubject(subject)
    }

    /// Records `action`; its buttons wait until the flow moves, the recording fails or `responseWait` passes, counted from
    /// the press, so a recording that never ends cannot keep them off. While they wait the sheet says why
    /// (`waitingLine`), and a second press is not taken: the buttons are off.
    package func perform(_ action: VerificationAction) {
        guard state.pending == nil else {
            return
        }
        interaction = .acted
        attempt += 1
        let mine = attempt
        move(to: VerificationSheetState(step: state.step, pending: action, notice: nil, camera: state.camera, subject: state.subject))
        awaitResponse(attempt: mine)
        let gateway = gateway
        let id = flow.id
        tasks.spawn { [weak self] in
            switch await gateway.submit(action, to: id) {
            case .failed(let failure):
                self?.settle(.submissionFailed(failure), attempt: mine)
            case .accepted:
                break
            }
        }
    }

    /// Why the buttons are off: the sentence the sheet shows while an action waits for the flow to move, none otherwise.
    package var waitingLine: String? {
        state.pending == nil ? nil : VerificationCopy.waiting
    }

    /// Scan Their Code: opens the camera, which the sheet's scan view shows while the step offers a scan.
    package func openCamera() {
        move(to: VerificationSheetState(step: state.step, pending: state.pending, notice: state.notice, camera: .scanning, subject: state.subject))
    }

    /// The camera saw the other device's code: closes it and records the scan (`scanQR`).
    package func scanned(_ bytes: [UInt8]) {
        move(to: VerificationSheetState(step: state.step, pending: state.pending, notice: state.notice, camera: .closed, subject: state.subject))
        perform(.scanQR(bytes))
    }

    /// Whether the sheet says the camera cannot be used: only while the person chooses how to verify, where comparing
    /// emoji is the way on; once they took it, or the check ended, the notice is left behind with its step (N28L-25: the
    /// finished sheet still told them to compare emoji under its Verified.).
    package var showsCameraProblem: Bool {
        guard case .failed = state.camera, case .choosingMethod = state.step else {
            return false
        }
        return true
    }

    /// The camera could not be used: closes it, and the sheet says why.
    package func cameraFailed(_ problem: CameraScanFailure) {
        move(to: VerificationSheetState(step: state.step, pending: state.pending, notice: state.notice, camera: .failed(problem), subject: state.subject))
    }

    /// Starts the wait of the action `mine`, from its press, for the flow to move: `noResponse` once `responseWait` passes
    /// on the clock, unless the flow moved, the recording failed or a newer action came first.
    private func awaitResponse(attempt mine: Int) {
        guard mine == attempt, state.pending != nil else {
            return
        }
        let clock = clock
        waits.spawn(tracked: activity, "form.verificationResponseWait") { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.responseWait)
            } catch {
                return
            }
            self?.settle(.noResponse, attempt: mine)
        }
    }

    /// Ends the wait of the action `mine` with `notice` when it is still pending.
    private func settle(_ notice: VerificationNotice, attempt mine: Int) {
        guard mine == attempt, state.pending != nil else {
            return
        }
        move(to: VerificationSheetState(step: state.step, pending: nil, notice: notice, camera: state.camera, subject: state.subject))
    }
}
