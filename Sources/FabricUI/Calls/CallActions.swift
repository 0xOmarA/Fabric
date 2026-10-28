package import FabricCore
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

    /// Actions over `registry`; `devices` says which camera a video answer uses.
    package init(registry: CallSessionRegistry, devices: CallDeviceChoice) {
        self.registry = registry
        self.devices = devices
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
