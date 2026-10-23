import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A guest verifies other people's devices by comparing emoji (EI 1.24, 1.36, ES 1.4.7): `m.sas.v1` only, by either
/// transport, never posted into a group room, and with no signature upload.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestVerificationInteropTests {
    /// Behind `guest_strict`, a guest (production sign-in, production `ProcessRuntime`) shares a group room with nio and
    /// with a Fabric member signed in on a second Mac. nio starts a request-less to-device SAS with the guest's device;
    /// the guest accepts and confirms through its production verification commands, both show the same numbers, and
    /// nio's own state shows the guest's device verified (strong oracle). With no direct chat joined, the guest's
    /// `startVerification` reaches nio's device by the request-less to-device start (`legacyDevice`, EI N1), which nio
    /// completes and records verified (strong oracle), and reaches the member by a to-device request (`user`), which the
    /// member answers and completes (weaker oracle, Fabric on both ends). Then the member opens a direct chat with the
    /// guest, which the guest joins: the member's request goes into it, the guest's `ready` offers only `m.sas.v1` (the
    /// member's flow reads it as the methods the guest offered) and both record the other device verified; the guest's
    /// own request to the member goes into that chat too and completes. The guest's log has no `/keys/signatures/upload`
    /// or `/keys/device_signing/upload`, no event of the guest's is sent into the group room, and `guest_strict` refuses
    /// nothing. Each flow with nio starts only once the guest's store lists nio's device (its key query answered), as a
    /// SAS can only fix the keys of a device the store knows (C70). The two flows in the direct chat are not run under
    /// the sweep's `hostile` profile, which moves every timeline timestamp ten years ahead, so EI rightly ignores an
    /// in-room request as one from the future (EI S9: more than 5 minutes ahead).
    @Test func guestVerifiesAnotherPersonsDeviceBySasWithoutUploadingSignatures() async throws {
        try await GuestPeerScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let nioUser = try await scenario.instance.registerUser(prefix: "nio")
            let memberUser = try await scenario.instance.registerUser(prefix: "member")
            let nio = try await scenario.peer(nioUser)
            let start = try await scenario.proxy.logMark()
            let guest = try await OwnedAccount.start(on: try await scenario.mac(named: "guest"), proxy: scenario.proxy) { mac in try await mac.signInAsGuest() }
            let member = try await OwnedAccount.start(on: try await scenario.mac(named: "member"), proxy: scenario.proxy) { mac in
                try await mac.signIn(memberUser.userID, password: memberUser.password)
            }
            let group = try await GuestPeerSteps.room(as: nioUser, encrypted: true, in: scenario)
            try await GuestPeerSteps.join(group, as: guest)
            try await GuestPeerSteps.join(group, as: member)
            try await nio.syncOnce()
            _ = try await nio.peer.send("ext_ei_nio_track", ["user": .string(guest.row.userId.rawValue)])
            let nioDevice = PeerDevice(user: nioUser.userID, device: nioUser.deviceID)

            // Act
            let incoming = try await GuestSas.nioStarts(with: guest, nio: nio, device: nioDevice)
            let towardNio = try await GuestSas.guestStartsLegacy(to: nioDevice, guest: guest, nio: nio)
            let byMessage = try await GuestSas.fabricFlow(initiator: guest, target: .user(member.row.userId), responder: member)
            let inDirectChat = try await DirectChatSas.ofThisRun(guest: guest, member: member)
            let log = try await scenario.proxy.log(since: start).filter { $0.accessToken == guest.token }
            let forbidden = try await scenario.proxy.guestState().forbidden
            await guest.stop()
            await member.stop()
            await nio.stop()

            // Assert
            #expect(incoming.codesMatch)
            #expect(incoming.fabricVerified)
            #expect(incoming.peerVerified)
            #expect(towardNio.codesMatch)
            #expect(towardNio.fabricVerified)
            #expect(towardNio.peerVerified)
            #expect(!byMessage.inRoom)
            #expect(byMessage.codesMatch)
            #expect(byMessage.initiatorVerified && byMessage.responderVerified)
            switch inDirectChat {
            case .ran(let memberRequest, let guestRequest):
                #expect(memberRequest.inRoom)
                #expect(memberRequest.readyMethods == [.sasV1])
                #expect(memberRequest.codesMatch)
                #expect(memberRequest.initiatorVerified && memberRequest.responderVerified)
                #expect(guestRequest.inRoom)
                #expect(guestRequest.codesMatch)
                #expect(guestRequest.initiatorVerified && guestRequest.responderVerified)
            case .notRunUnderHostile:
                #expect(HarnessEnvironment.current.profileSweep.runs(.hostile))
            }
            #expect(log.filter { $0.path.contains("/keys/signatures/upload") || $0.path.contains("/keys/device_signing/upload") }.isEmpty)
            #expect(log.filter { $0.method == "PUT" && ($0.path.removingPercentEncoding ?? $0.path).contains("/rooms/\(group.rawValue)/send/") }.isEmpty)
            #expect(forbidden == 0)
        }
    }
}

/// The two flows in a direct chat between the guest and the member, or why this run leaves them out.
enum DirectChatSas: Sendable {
    /// Both ran: the member's request to the guest, then the guest's request to the member.
    case ran(memberRequest: FabricSasEnd, guestRequest: FabricSasEnd)
    /// The sweep's `hostile` profile moves every timeline timestamp ten years ahead, so EI ignores an in-room request
    /// as one from the future (EI S9) and neither flow can start.
    case notRunUnderHostile

    /// The member opens a direct chat with the guest, which the guest joins, and each starts a verification in it; under
    /// the `hostile` profile nothing.
    static func ofThisRun(guest: OwnedAccount, member: OwnedAccount) async throws -> DirectChatSas {
        guard !HarnessEnvironment.current.profileSweep.runs(.hostile) else {
            return .notRunUnderHostile
        }
        let roomsBefore = try await GuestSas.rooms(of: guest)
        try await member.submit(OpenDMCommand(user: guest.row.userId), lane: .independent)
        let direct = try await GuestSas.waitForNewRoom(of: guest, excluding: roomsBefore)
        try await GuestPeerSteps.join(direct, as: guest)
        try await GuestPeerSteps.waitForMember(guest.row.userId, joinedIn: direct, of: member)
        try await GuestPeerSteps.waitForDirect(direct, of: member)
        try await GuestPeerSteps.waitForDirect(direct, of: guest)
        let memberRequest = try await GuestSas.fabricFlow(initiator: member, target: .user(guest.row.userId), responder: guest)
        let guestRequest = try await GuestSas.fabricFlow(initiator: guest, target: .user(member.row.userId), responder: member)
        return .ran(memberRequest: memberRequest, guestRequest: guestRequest)
    }
}

/// A user's device.
struct PeerDevice: Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
}

/// How a SAS with nio ended.
struct NioSasEnd: Sendable {
    /// The numbers both sides showed are the same.
    let codesMatch: Bool
    /// The guest's flow ended verified.
    let fabricVerified: Bool
    /// nio's state shows the guest's device verified.
    let peerVerified: Bool
}

/// How a SAS between two Fabric accounts ended.
struct FabricSasEnd: Sendable {
    /// Whether the initiator's flow went through a room (otherwise by to-device messages).
    let inRoom: Bool
    /// The methods the responder's `ready` offered, as the initiator's flow read them.
    let readyMethods: [VerificationMethod]
    /// The numbers both sides showed are the same.
    let codesMatch: Bool
    /// The initiator's flow ended verified.
    let initiatorVerified: Bool
    /// The responder's flow ended verified.
    let responderVerified: Bool
}

/// The verification steps of the guest scenarios, through each account's production `e2ee.verification` commands.
enum GuestSas {
    /// Once the guest's store lists nio's `device`, nio starts its legacy to-device SAS with the guest's device; the guest
    /// accepts and confirms.
    static func nioStarts(with guest: OwnedAccount, nio: NioPeer, device: PeerDevice) async throws -> NioSasEnd {
        try await waitUntilListed(device, by: guest)
        let txn = try await nio.peer.send(
            "ext_ei_nio_sas_start", ["user": .string(guest.row.userId.rawValue), "device": .string(guest.row.deviceId.rawValue), "duplicate": false]
        ).decode(String.self, at: "txn")
        let flow = try FlowID(txn)
        _ = try await waitForPhase(of: flow, in: guest, "the start") { if case .requested = $0 { true } else { false } }
        try await act(.accept, on: flow, as: guest)
        let comparing = try await syncNioUntil(nio, flow: flow, in: guest) { if case .sasComparing = $0 { true } else { false } }
        let nioCodes = try await codes(of: txn, nio: nio)
        _ = try await nio.peer.send("ext_ei_nio_sas_confirm", ["txn": .string(txn), "duplicate": false])
        try await act(.confirmSas, on: flow, as: guest)
        let done = try await syncNioUntil(nio, flow: flow, in: guest) { !$0.isOpen }
        try await nioSync(nio)
        return NioSasEnd(codesMatch: decimals(of: comparing) == nioCodes, fabricVerified: isVerified(done), peerVerified: try await nioVerified(txn, nio: nio))
    }

    /// Once the guest's store lists nio's device, the guest starts a request-less to-device SAS with it (`legacyDevice`);
    /// nio accepts and confirms.
    static func guestStartsLegacy(to peer: PeerDevice, guest: OwnedAccount, nio: NioPeer) async throws -> NioSasEnd {
        try await waitUntilListed(peer, by: guest)
        let before = try await flows(of: guest).map(\.id)
        try await guest.submit(VerificationCommand.start(.legacyDevice(peer.user, peer.device)), lane: .independent)
        let started = try await waitForNewFlow(of: guest, excluding: before, peer: peer.user)
        let txn = started.id.rawValue
        try await nioSync(nio)
        _ = try await nio.peer.send("ext_ei_nio_sas_accept", ["txn": .string(txn), "duplicate": false])
        let comparing = try await syncNioUntil(nio, flow: started.id, in: guest) { if case .sasComparing = $0 { true } else { false } }
        try await act(.confirmSas, on: started.id, as: guest)
        let nioCodes = try await codes(of: txn, nio: nio)
        _ = try await nio.peer.send("ext_ei_nio_sas_confirm", ["txn": .string(txn), "duplicate": false])
        let done = try await syncNioUntil(nio, flow: started.id, in: guest) { !$0.isOpen }
        return NioSasEnd(codesMatch: decimals(of: comparing) == nioCodes, fabricVerified: isVerified(done), peerVerified: try await nioVerified(txn, nio: nio))
    }

    /// `initiator` starts a verification with `target`, `responder` accepts, the initiator starts SAS and both confirm.
    static func fabricFlow(initiator: OwnedAccount, target: VerificationTarget, responder: OwnedAccount) async throws -> FabricSasEnd {
        let before = try await flows(of: initiator).map(\.id)
        let theirsBefore = try await flows(of: responder).map(\.id)
        try await initiator.submit(VerificationCommand.start(target), lane: .independent)
        let started = try await waitForNewFlow(of: initiator, excluding: before, peer: responder.row.userId)
        let incoming: FlowSummary
        do {
            incoming = try await waitForNewFlow(of: responder, excluding: theirsBefore, peer: initiator.row.userId)
        } catch GuestSasError.noFlow(let peer, let held) {
            let theirs = try await flows(of: initiator).map { "\($0.id.rawValue) \($0.peerUser.rawValue) \($0.transport) \($0.phase)" }
            var seen: [String] = []
            for flow in try await flows(of: initiator) where isInRoom(flow.transport) {
                guard let event = try? EventId(flow.id.rawValue) else {
                    continue
                }
                let placed = try await responder.readers().read { snapshot throws(StoreFailure) in
                    try snapshot.query(SasEventProbe.state, event.rawValue)
                }.value
                seen.append("\(event.rawValue): \(placed)")
            }
            throw GuestSasError.noFlow(peer: peer, held: held + ["initiator's:"] + theirs + ["responder's view of the requests:"] + seen)
        }
        try await act(.accept, on: incoming.id, as: responder)
        let ready = try await waitForPhase(of: started.id, in: initiator, "ready") { if case .ready = $0 { true } else { false } }
        try await act(.startSas, on: started.id, as: initiator)
        let initiatorCodes = try await waitForPhase(of: started.id, in: initiator, "comparing") { if case .sasComparing = $0 { true } else { false } }
        let responderCodes = try await waitForPhase(of: incoming.id, in: responder, "comparing") { if case .sasComparing = $0 { true } else { false } }
        try await act(.confirmSas, on: started.id, as: initiator)
        try await act(.confirmSas, on: incoming.id, as: responder)
        let initiatorEnd = try await waitForPhase(of: started.id, in: initiator, "the end") { !$0.isOpen }
        let responderEnd = try await waitForPhase(of: incoming.id, in: responder, "the end") { !$0.isOpen }
        let methods: [VerificationMethod]
        if case .ready(let info) = ready.phase {
            methods = info.theirMethods
        } else {
            methods = []
        }
        return FabricSasEnd(
            inRoom: Self.isInRoom(started.transport), readyMethods: methods,
            codesMatch: decimals(of: initiatorCodes) != nil && decimals(of: initiatorCodes) == decimals(of: responderCodes),
            initiatorVerified: isVerified(initiatorEnd), responderVerified: isVerified(responderEnd))
    }

    /// Waits until `owned`'s store lists `peer`'s device (a key query answered it), the only device whose keys a SAS can fix
    /// (C70): a start that arrives before it ends the flow `peerDeviceUnknown`.
    static func waitUntilListed(_ peer: PeerDevice, by owned: OwnedAccount) async throws {
        let readers = try owned.readers()
        let key = "\(peer.user.rawValue) \(peer.device.rawValue)"
        _ = try await eventuallyFinds("the store lists \(key)", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ListedDeviceProbe.byKey, key) }.value.first
        }
    }

    /// Waits until `owned`'s store holds a room it did not hold before (`excluding`); the room.
    static func waitForNewRoom(of owned: OwnedAccount, excluding: [RoomId]) async throws -> RoomId {
        let reads = GuestStoreReads(paths: owned.mac.paths, profile: .host)
        let account = owned.account
        return try await eventuallyFinds("a new room arrived", timeout: .seconds(60)) {
            try await reads.joinedOrInvitedRooms(of: account).first { !excluding.contains($0) }
        }
    }

    /// The rooms `owned`'s store holds as joined or invited.
    static func rooms(of owned: OwnedAccount) async throws -> [RoomId] {
        try await GuestStoreReads(paths: owned.mac.paths, profile: .host).joinedOrInvitedRooms(of: owned.account)
    }

    /// Every flow of `owned`'s store.
    static func flows(of owned: OwnedAccount) async throws -> [FlowSummary] {
        let reader = VerificationFlowReader(device: OwnDevice(user: owned.row.userId, device: owned.row.deviceId, account: owned.account))
        return try await owned.readers().read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.value
    }

    /// Waits until `owned`'s store holds a flow with `peer` that is not in `excluding`; when none comes, the error names
    /// every flow the store holds.
    static func waitForNewFlow(of owned: OwnedAccount, excluding: [FlowID], peer: UserId) async throws -> FlowSummary {
        do {
            return try await eventuallyFinds("a new flow with \(peer.rawValue)", timeout: .seconds(60)) {
                try await flows(of: owned).first { !excluding.contains($0.id) && $0.peerUser == peer }
            }
        } catch {
            let held = try await flows(of: owned).map { "\($0.id.rawValue) \($0.peerUser.rawValue) \($0.transport) \($0.phase)" }
            throw GuestSasError.noFlow(peer: peer.rawValue, held: held)
        }
    }

    /// Waits until flow `id` of `owned` is in a phase `matches` accepts.
    static func waitForPhase(
        of id: FlowID, in owned: OwnedAccount, _ what: String, _ matches: @escaping @Sendable (VerificationPhase) -> Bool
    ) async throws -> FlowSummary {
        try await eventuallyFinds("flow \(id.rawValue) reaches \(what)", timeout: .seconds(60)) {
            try await flows(of: owned).first { $0.id == id && matches($0.phase) }
        }
    }

    /// Syncs nio once a second until flow `id` of `owned` is in a phase `matches` accepts.
    static func syncNioUntil(
        _ nio: NioPeer, flow id: FlowID, in owned: OwnedAccount, _ matches: @escaping @Sendable (VerificationPhase) -> Bool
    ) async throws -> FlowSummary {
        for _ in 0..<60 {
            try await nioSync(nio)
            if let found = try await flows(of: owned).first(where: { $0.id == id && matches($0.phase) }) {
                return found
            }
        }
        throw HarnessFailure.malformed(what: "flow \(id.rawValue)", reason: "never reached the phase")
    }

    /// The numbers nio shows for flow `txn`, syncing nio (once a second, at most 30 times) until it holds the guest's
    /// key and can compute them.
    static func codes(of txn: String, nio: NioPeer) async throws -> [Int] {
        for _ in 0..<30 {
            try await nioSync(nio)
            if let codes = try? await nio.peer.send("ext_ei_nio_sas_codes", ["txn": .string(txn)]).decode([Int64].self, at: "decimals"), codes.count == 3 {
                return codes.map(Int.init)
            }
        }
        throw HarnessFailure.malformed(what: "nio's codes of flow \(txn)", reason: "nio never held the guest's key")
    }

    /// nio syncs, reacting to what arrived, and sends what it queued.
    static func nioSync(_ nio: NioPeer) async throws {
        _ = try await nio.peer.send("ext_ei_nio_sas_sync", ["duplicate": false, "timeout_s": 1])
    }

    /// Whether nio verified the guest's device in flow `txn`.
    static func nioVerified(_ txn: String, nio: NioPeer) async throws -> Bool {
        let state = try await nio.peer.send("ext_ei_nio_sas_state", ["txn": .string(txn)])
        guard try state.decode(Bool.self, at: "known") else {
            return false
        }
        return try state.decode(Bool.self, at: "verified") && state.decode(Bool.self, at: "device_verified")
    }

    /// Applies `action` to flow `id` through `owned`'s production command.
    static func act(_ action: VerificationAction, on id: FlowID, as owned: OwnedAccount) async throws {
        try await owned.submit(VerificationCommand.act(id, action), lane: .independent)
    }

    /// The three numbers a comparing flow shows.
    static func decimals(of flow: FlowSummary) -> [Int]? {
        guard case .sasComparing(let display) = flow.phase, let decimals = display.codes.decimals else {
            return nil
        }
        return [decimals.first, decimals.second, decimals.third]
    }

    /// Whether a transport is a room's.
    static func isInRoom(_ transport: FlowTransport) -> Bool {
        if case .inRoom = transport {
            return true
        }
        return false
    }

    /// Whether a flow ended verified.
    static func isVerified(_ flow: FlowSummary) -> Bool {
        if case .done(.verified) = flow.phase {
            return true
        }
        return false
    }
}

/// Why a verification step did not go on.
enum GuestSasError: Error {
    /// No new flow with `peer` came; the flows the store held.
    case noFlow(peer: String, held: [String])
}

/// How the responder's store holds an in-room request event: stored or not, decrypted or undecryptable with its reason.
private enum SasEventProbe: StoreQuery {
    /// By event ID.
    case state

    /// The event ID.
    typealias Bindings = String
    /// A description.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT 'stored' || coalesce(' undecryptable ' || u.reason, '') || CASE WHEN d.event_nid IS NULL THEN '' ELSE ' decrypted' END
        FROM event_ref AS e LEFT JOIN undecryptable AS u ON u.event_nid = e.event_nid
        LEFT JOIN decrypted_event AS d ON d.event_nid = e.event_nid WHERE e.event_id = ?1
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A device the store lists.
private enum ListedDeviceProbe: StoreQuery {
    /// By `user device`.
    case byKey

    /// The user ID and device ID, separated by a space.
    typealias Bindings = String
    /// The device ID.
    typealias Row = String

    /// The SQL: listing 1 is a listed device.
    var sql: StaticString {
        """
        SELECT d.device_id FROM device AS d JOIN user_ref AS u ON u.user_nid = d.user_nid
        WHERE u.user_id || ' ' || d.device_id = ?1 AND d.listing = 1
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
