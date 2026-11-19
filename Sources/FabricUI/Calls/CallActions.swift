internal import FabricAccount
package import FabricCore
internal import FabricStrings
package import FabricVoIP

/// What the call surfaces ask of the call machinery when a control is pressed.
///
/// The surfaces never own a session (ES 1.6.4, V4): a press is a request to the registry, and the change it
/// causes comes back as the next snapshot of the session. The protocol is the seam between the AppKit views
/// and the registry, so the views are tested with a recorder and the registry's wiring with the real thing.
package protocol CallActions: Sendable {
    /// Answers the invite presented in `room`, hanging up the active call first.
    func answer(in room: RoomId) async
    /// Declines the invite presented in `room`.
    func decline(in room: RoomId) async
    /// Ends the call of `room` (declines it while it is only presented).
    func hangUp(in room: RoomId) async
    /// Mutes or unmutes a local track of the call of `room`.
    func setMute(_ track: LocalTrackKind, _ state: MuteState, in room: RoomId) async
    /// Holds (`true`) or resumes the call of `room` through `m.call.negotiate` (DESIGN.md 3.25.8), and says how it ended
    /// once the other side answered or the change was undone, so the window can say a hold or resume that did not work.
    func setHold(_ held: Bool, in room: RoomId) async -> MediaChangeOutcome
    /// Sends one keypad tone as DTMF in the call of `room` (the keypad, spec "DTMF"), saying whether the call took it.
    func sendTone(_ tone: DialTone, in room: RoomId) async -> ToneOutcome
    /// Turn On Camera: adds the camera to the voice call, or the call placed by sharing, of `room` (3.25.9), returning
    /// once the other side answered or the change was undone.
    func turnOnCamera(in room: RoomId) async -> MediaChangeOutcome
    /// Starts (`true`, through the system's picker) or stops sharing the screen in the call of `room` (3.25.6), and
    /// says how it ended, so the window can show the failure or the System Settings alert.
    func setSharing(_ sharing: Bool, in room: RoomId) async -> ShareChange
    /// Call Back in an ended call window: places a call to the person of `room` again, and says how that ended, so the
    /// window can say why no call was placed.
    func callBack(in room: RoomId) async -> CallBackOutcome
    /// Whether the call of `room` can send keypad tones now, asked of the call's media again as the more menu opens
    /// (the media can start carrying tones after its last report); nil where that cannot be told, so the last report
    /// stands.
    func recheckKeypad(in room: RoomId) async -> KeypadAvailability?
}

extension CallActions {
    /// Actions that cannot ask the media again tell nothing: the last report stands.
    package func recheckKeypad(in room: RoomId) async -> KeypadAvailability? {
        nil
    }
}

/// The actions over the account's `CallSessionRegistry`.
///
/// Answering needs a capture plan, which depends on the call and on the camera the user pinned: a voice call
/// answers with the microphone only, a video call adds the camera, because the answer's video section is
/// `recvOnly` when no camera is captured (V7). A call placed by sharing (its invite describes an `m.screenshare`
/// stream and no `m.usermedia` stream) is answered with the microphone and no camera, one `m.usermedia` stream
/// (CR-W14-17 (5)). The plan is read from `devices` at the time of the press.
package struct RegistryCallActions: CallActions {
    /// The registry.
    private let registry: CallSessionRegistry
    /// The devices the user chose.
    private let devices: CallDeviceChoice
    /// What starting a share asks of the app: the system's picker, then the share (`CallMediaChange.startSharing`).
    private let startSharing: @Sendable (RoomId) async -> ShareChange
    /// What Call Back asks of the app: a call to the room's other user, placed under the placing fact.
    private let placeCall: @Sendable (RoomId) async -> CallBackOutcome

    /// Actions over `registry`; `devices` says which camera a video answer and Turn On Camera use; `startSharing`
    /// presents the picker for Share My Screen and `placeCall` places Call Back's call.
    package init(
        registry: CallSessionRegistry, devices: CallDeviceChoice, startSharing: @escaping @Sendable (RoomId) async -> ShareChange = { _ in .cancelled },
        placeCall: @escaping @Sendable (RoomId) async -> CallBackOutcome = { _ in .placed }
    ) {
        self.registry = registry
        self.devices = devices
        self.startSharing = startSharing
        self.placeCall = placeCall
    }

    /// Answers with the plan of the invite's media and placement.
    package func answer(in room: RoomId) async {
        let camera = devices.camera
        let plan: CapturePlan =
            switch await ringing(in: room) {
            case .voice, .sharedScreen: CapturePlan(audio: .microphone, video: .none)
            case .video: CapturePlan(audio: .microphone, video: .camera(camera))
            }
        await registry.answer(in: room, capture: plan)
    }

    /// What the invite ringing in `room` asks of the answer; a voice call when none rings there, since the
    /// registry ignores an answer to nothing anyway.
    private func ringing(in room: RoomId) async -> RingingInvite {
        let ringing = await registry.sessions().first { $0.call.room == room }
        guard let ringing, case .incoming(let invite) = ringing.phase else {
            return .voice
        }
        switch (invite.streams.placement, invite.media) {
        case (.bySharing, _): return .sharedScreen
        case (.userMedia, .voice): return .voice
        case (.userMedia, .video): return .video
        }
    }

    /// Declines through the registry.
    package func decline(in room: RoomId) async {
        await registry.decline(in: room)
    }

    /// Hangs up through the registry.
    package func hangUp(in room: RoomId) async {
        await registry.hangUp(in: room)
    }

    /// Mutes or unmutes through the registry.
    package func setMute(_ track: LocalTrackKind, _ state: MuteState, in room: RoomId) async {
        await registry.setMute(track, state, in: room)
    }

    /// Holds or resumes through `m.call.negotiate`, returning once the other side answered or the change was undone; the
    /// call's state comes back as the next snapshot.
    package func setHold(_ held: Bool, in room: RoomId) async -> MediaChangeOutcome {
        await registry.change(held ? .hold : .resume, in: room)
    }

    /// Sends the tone through the registry.
    package func sendTone(_ tone: DialTone, in room: RoomId) async -> ToneOutcome {
        await registry.sendTone(tone, in: room)
    }

    /// Asks the registry, which asks the call's media again and applies the answer to the call.
    package func recheckKeypad(in room: RoomId) async -> KeypadAvailability? {
        await registry.recheckKeypad(in: room)
    }

    /// Adds the chosen camera through `m.call.negotiate`, returning how the change ended.
    package func turnOnCamera(in room: RoomId) async -> MediaChangeOutcome {
        await registry.change(.turnOnCamera(.camera(devices.camera)), in: room)
    }

    /// Starts a share through the app's picker, or stops it through the registry's `stopSharing`, whose session picks
    /// how: a call placed by sharing mutes its screen (its stream carries the microphone, so the call goes on), any
    /// other call stops the screen track and its capture at once and only then removes the stream through
    /// `m.call.negotiate`, so no screen frame leaves the Mac after Stop Sharing.
    package func setSharing(_ sharing: Bool, in room: RoomId) async -> ShareChange {
        guard !sharing else {
            return await startSharing(room)
        }
        _ = await registry.change(.stopSharing, in: room)
        return .done
    }

    /// Places Call Back's call through the app.
    package func callBack(in room: RoomId) async -> CallBackOutcome {
        await placeCall(room)
    }
}

/// How Call Back in an ended call window ended (3.25.5).
nonisolated package enum CallBackOutcome: Sendable, Equatable {
    /// The call was placed, or the room's own call was brought forward instead; the window has nothing to say.
    case placed
    /// No call was placed, for this reason, which the ended window says.
    case refused(CallBackRefusal)
}

/// Why Call Back placed no call, in the words the main window uses for the same refusal of its call button.
nonisolated package enum CallBackRefusal: Sendable, Equatable {
    /// The room is no longer one with one other person.
    case notOneToOne
    /// The conversation's members could not be read.
    case peerUnreadable
    /// The account is a guest's, which is not offered calls on its server.
    case needsFullAccount
    /// The room's power levels refuse the invite.
    case belowInviteLevel
    /// Another call is under way.
    case anotherCall
    /// The call could not start here (its capture or identifier).
    case notStarted

    /// The words of the refusal.
    @MainActor package var text: String {
        switch self {
        case .notOneToOne: L10n.callNotOneToOne()
        case .peerUnreadable: L10n.callPeerUnreadable()
        case .needsFullAccount: GuestCopy.needsFullAccount(.placeCall)
        case .belowInviteLevel: L10n.callBelowInviteLevel()
        case .anotherCall: L10n.callAnotherCallReason()
        case .notStarted: L10n.callNotStarted()
        }
    }
}

/// What a ringing invite asks of the answer's capture.
private enum RingingInvite {
    /// A voice call: the microphone.
    case voice
    /// A video call: the microphone and the camera.
    case video
    /// A call placed by sharing: the microphone and no camera.
    case sharedScreen
}

/// How a press of the screen share control ended (DESIGN.md 3.25.6).
nonisolated package enum ShareChange: Sendable, Equatable {
    /// The share started, or stopped: a stop has no failure, since the share ends on this Mac at once.
    case done
    /// The user closed the system's picker without choosing; nothing changed.
    case cancelled
    /// ScreenCaptureKit refused the capture with its user-declined error, the system's privacy setting refusing Fabric:
    /// the System Settings alert.
    case refusedAccess
    /// The picker could not be shown, the capture did not start or the negotiation failed: "Couldn't share your screen",
    /// and the call is as it was.
    case failed
}
