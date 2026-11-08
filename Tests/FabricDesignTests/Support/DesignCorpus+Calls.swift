import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestServer
import FabricVoIP

/// Row 23 (DESIGN.md 5.2): calls as `m.call.*` events between the peers and Fabric's production registry, signalling,
/// intake and window, with the scene's `ScriptedCallEngine` in place of WebRTC. Alice's peer calls Noor in their DM on
/// Wednesday just before ten; Noor answers through the window's call destination (as a notification's Answer action
/// navigates), the engine answers the offer, Fabric sends `m.call.answer` through its send path, and the engine reports
/// the connection, so the call is in progress. Half a minute later Ben's peer calls Noor in their DM, and the call
/// rings. The store holds both invites; the window's call registry holds Alice's call connected and Ben's ringing.
extension DesignCorpus {
    /// How long each invite rings, in milliseconds (`lifetime`): longer than the corpus's last minutes and the renders
    /// after them, so Ben's call still rings when a render draws it.
    static let callLifetime = 600_000

    /// Row 23's steps: Ben's DM on Monday afternoon, Alice's call and Ben's on Wednesday morning.
    func callSteps() -> [CorpusStep] {
        let setUp = action(at: CorpusTime.monday(hour: 16, minute: 45)) { corpus in
            let ben = try await corpus.peer(.ben)
            let room = try await ben.createRoom(inviting: [try corpus.user(.noor)], encrypted: true)
            corpus.manifest.rooms[.benDirect] = room
            try await corpus.setDisplayName(of: .ben, in: room)
            try await corpus.noorAccepts(room)
            try await corpus.markDirect(room, with: .ben)
            corpus.manifest.expect(.direct(room), for: .calls)
        }
        let alice = action(at: CorpusTime.wednesday(hour: 9, minute: 58)) { corpus in
            try await corpus.callAndAnswer(from: .alice, in: try corpus.room(.aliceDirect), call: "alice-call")
            corpus.manifest.made(.aliceCall)
        }
        let ben = action(at: CorpusTime.wednesday(hour: 9, minute: 59, second: 30)) { corpus in
            let room = try corpus.room(.benDirect)
            let invite = try await corpus.peerSends(Self.callInvite(id: "ben-call", party: "ben-phone"), type: "m.call.invite", from: .ben, in: room)
            corpus.manifest.expect(.decrypted(invite, in: room), for: .calls)
            corpus.manifest.made(.benCalling)
        }
        return [setUp, alice, ben]
    }

    /// `person`'s peer invites Noor to the call `call` in `room`; the window answers it as Answer does, and once the
    /// registry is connecting the engine reports the connection, so the call is in progress.
    func callAndAnswer(from person: CorpusPerson, in room: RoomId, call: String) async throws {
        let invite = try await peerSends(Self.callInvite(id: call, party: "\(person.localpart)-phone"), type: "m.call.invite", from: person, in: room)
        manifest.expect(.decrypted(invite, in: room), for: .calls)
        let calls = session.calls
        try await scene.settle("\(person.localpart)'s call ringing in the window") { Self.isIncoming(calls.live[room]?.phase) }
        guard let controller = scene.composition.window else {
            throw CorpusFailure.fabric("no main window")
        }
        controller.navigate(to: .call(session.surface.key, room, try CallID(call), .answer))
        try await scene.settle("Noor's answer to \(person.localpart)'s call connecting") { Self.isConnecting(calls.live[room]?.phase) }
        guard let media = calls.live[room]?.phase.mediaSession else {
            throw CorpusFailure.fabric("the answered call holds no media session")
        }
        scene.callEngine.connect(media)
        try await scene.settle("\(person.localpart)'s call in progress") { Self.isConnected(calls.live[room]?.phase) }
    }

    /// Settles until the window's call registry holds Alice's call in progress and Ben's ringing, recording both states.
    func checkCalls() async throws {
        let calls = session.calls
        let alice = try room(.aliceDirect)
        let ben = try room(.benDirect)
        try await scene.settle("Alice's call in progress and Ben's ringing") {
            Self.isConnected(calls.live[alice]?.phase) && Self.isIncoming(calls.live[ben]?.phase)
        }
        manifest.select(.callConnected, for: .calls)
        manifest.select(.callRinging, for: .calls)
    }

    /// A version 1 `m.call.invite` content of the call `id` from the party `party`, offering audio.
    static func callInvite(id: String, party: String) -> JSONValue {
        [
            "call_id": .string(id), "party_id": .string(party), "version": "1", "lifetime": .number(JSONNumber(callLifetime)),
            "offer": ["type": "offer", "sdp": .string(ScriptedCallEngine.sdp)],
        ]
    }

    /// Whether `phase` is an invite the user decides on.
    static func isIncoming(_ phase: CallSessionPhase?) -> Bool {
        if case .incoming = phase { true } else { false }
    }

    /// Whether `phase` has exchanged offer and answer and waits for the connection.
    static func isConnecting(_ phase: CallSessionPhase?) -> Bool {
        if case .connecting = phase { true } else { false }
    }

    /// Whether `phase` is a call in progress.
    static func isConnected(_ phase: CallSessionPhase?) -> Bool {
        if case .connected = phase { true } else { false }
    }
}
