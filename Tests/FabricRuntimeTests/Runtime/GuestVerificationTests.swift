import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// A guest verifies another person's device by comparing emoji (EI 1.24, 1.36, ES 1.4.7): `m.sas.v1` only, by to-device
/// messages while the two share no direct chat and in the direct chat once the guest joined one, never posted into a
/// group room, and with no signature upload. A guest and a member, each owned by its own production `ProcessRuntime`
/// (the guest's of `GuestWorld`, the member's a second process environment on the same server and clock), share
/// Hosty's encrypted group room; every step goes through the production verification commands and every read follows
/// a settle. A to-device flow moves no clock: each of its messages is one the model hands to the other device's next
/// `/sync`. An in-room step is an encrypted send, which waits for the room's device lists within the sharing step's
/// bound when its encryption ran first (EI 1.17), so while a step's outcome is not stored yet the clock moves to the
/// next deadline, at most `GuestVerificationPair.deadlineSteps` times; no bound of a flow (minutes) comes near.
///
/// Weaker oracle (Fabric on both ends): the SAS arithmetic against an independent implementation is
/// `SasInteropTests`' (vodozemac), and a member's SAS against nio is `NioSasIntegrationTests`'.
@Suite(.serialized, .scratchDirectory)
struct GuestVerificationTests {
    /// With no direct chat joined, the guest's start with `.user(member)` goes by to-device message offering only
    /// `m.sas.v1`; the member accepts, the guest starts SAS, both show the same three numbers and confirm, and both flows
    /// end verified, the guest holding the member's master key verified locally (a held verification, EI 1.23). The
    /// guest's device sends no signature or cross-signing upload and nothing into the group room, and
    /// every request it sends is on the spec's guest list for v1.19.
    @Test func aGuestsVerificationOfAMemberWithNoDirectChatGoesByToDeviceAndUploadsNoSignature() async throws {
        // Arrange
        let pair = try await GuestVerificationPair.start()
        let start = pair.world.server.exchanges.count

        // Act
        let end = try await pair.verify(initiatedBy: .guest)
        let requests = pair.world.guestRequests(from: start)
        let pin = try await pair.guestPinOfMember()
        await pair.end()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(end.transports == [.toDevice, .toDevice])
        #expect(end.decimals.count == 2)
        #expect(end.decimals[0] != nil)
        #expect(end.decimals[0] == end.decimals[1])
        #expect(end.verified == [true, true])
        #expect(end.guestMethods == [.sasV1])
        #expect(pin == .verified)
        #expect(GuestVerificationPair.signingUploads(in: requests) == [])
        #expect(pair.groupSends(in: requests) == [])
        #expect(unlisted == [])
    }

    /// A request-less start (`legacyDevice`, EI N1), as a peer without request support sends and receives it: the guest's
    /// start to the member's device, and the member's start to the guest's device, which the guest accepts. Both go by
    /// to-device message, both sides show the same three numbers and confirm, and both flows end verified, the guest
    /// holding the member's master key verified locally (a held verification, EI 1.23); the guest's
    /// device uploads no signature, sends nothing into the group room, and every request it sends is on the spec's
    /// guest list for v1.19.
    @Test(arguments: [GuestVerificationSide.guest, .member])
    func aRequestlessStartBetweenAGuestAndAMemberEndsVerifiedByToDeviceWithoutSignatureUploads(_ initiator: GuestVerificationSide) async throws {
        // Arrange
        let pair = try await GuestVerificationPair.start()
        let start = pair.world.server.exchanges.count

        // Act
        let end = try await pair.verifyWithoutRequest(initiatedBy: initiator)
        let requests = pair.world.guestRequests(from: start)
        let pin = try await pair.guestPinOfMember()
        await pair.end()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(end.transports == [.toDevice, .toDevice])
        #expect(end.decimals.count == 2)
        #expect(end.decimals[0] != nil)
        #expect(end.decimals[0] == end.decimals[1])
        #expect(end.verified == [true, true])
        #expect(pin == .verified)
        #expect(GuestVerificationPair.signingUploads(in: requests) == [])
        #expect(pair.groupSends(in: requests) == [])
        #expect(unlisted == [])
    }
}

extension GuestVerificationTests {
    /// The member opens a direct chat with the guest, which the guest joins, and starts a verification with the guest:
    /// with the member as initiator the request goes into that chat and the guest's `ready` offers only `m.sas.v1` (the
    /// member's flow reads it as the methods the guest offered); with the guest as initiator its request goes into the
    /// chat too. Both sides show the same three numbers and end verified, the guest holding the member's master key
    /// verified locally (a held verification, EI 1.23). The guest's device uploads no signature, sends
    /// nothing into the group room, and every request it sends is on the spec's guest list for v1.19.
    @Test(arguments: [GuestVerificationSide.member, .guest])
    func inTheirDirectChatARequestGoesIntoTheChatAndTheGuestOffersSasOnly(_ initiator: GuestVerificationSide) async throws {
        // Arrange
        let pair = try await GuestVerificationPair.start()
        let direct = try await pair.openDirectChat()
        let start = pair.world.server.exchanges.count

        // Act
        let end = try await pair.verify(initiatedBy: initiator)
        let requests = pair.world.guestRequests(from: start)
        let pin = try await pair.guestPinOfMember()
        await pair.end()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(end.transports == [.inRoom(direct), .inRoom(direct)])
        #expect(end.guestMethods == [.sasV1])
        #expect(end.decimals.count == 2)
        #expect(end.decimals[0] != nil)
        #expect(end.decimals[0] == end.decimals[1])
        #expect(end.verified == [true, true])
        #expect(pin == .verified)
        #expect(GuestVerificationPair.signingUploads(in: requests) == [])
        #expect(pair.groupSends(in: requests) == [])
        #expect(unlisted == [])
    }
}

/// Which side of the pair starts a flow.
enum GuestVerificationSide: Sendable, CustomTestStringConvertible {
    /// The guest.
    case guest
    /// The member.
    case member

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// How one SAS flow between the guest and the member ended.
struct GuestSasEnd: Sendable, Equatable {
    /// The initiator's and the responder's transports.
    let transports: [FlowTransport]
    /// The three numbers each side showed while comparing (initiator first), absent where none were shown.
    let decimals: [[Int]?]
    /// Whether the initiator's and the responder's flows ended verified.
    let verified: [Bool]
    /// The methods the guest's side offered (its `ready` or the member's view of it).
    let guestMethods: [VerificationMethod]
}

/// A guest and a member, each owned by its own process runtime on one server and clock, both joined to Hosty's
/// encrypted group room and holding each other's device keys.
struct GuestVerificationPair: Sendable {
    /// The guest's world.
    let world: GuestWorld
    /// The guest's runtime.
    let guestLaunch: GuestLaunch
    /// The member's process environment.
    let memberUnit: RuntimeUnit
    /// The member's runtime.
    let memberRuntime: ProcessRuntime
    /// Its run.
    let memberRunning: Task<Void, Never>
    /// The member's account.
    let memberKey: AccountKey
    /// The member as the model registered it.
    let member: ModelAccount
    /// Hosty's group room.
    let group: RoomId

    /// The pair, settled: both owners own their accounts, joined the group room and queried each other's keys.
    static func start() async throws -> GuestVerificationPair {
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"])
        let member = try world.model.registerUser("member")
        let memberUnit = try await RuntimeUnit.make(role: .app, time: world.time.timeSource, sender: world.server.sender(time: world.time.timeSource))
        let session = SignedInSession(
            homeserver: try HomeserverURL(validating: "https://example.org"), userId: member.userId, deviceId: member.deviceId, api: .legacy,
            tokens: IssuedTokens(access: member.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
        let creation = AccountCreation(stores: AppStoreCreation(environment: memberUnit.environment), recovery: memberUnit.environment.creationRecovery)
        let memberKey = try await creation.create(for: .member(session))
        world.model.bind(memberKey, to: member)
        let guestLaunch = try await world.launch()
        let memberRuntime = try memberUnit.processRuntime()
        let recorder = OwnershipRecorder(memberRuntime.coordinator, account: memberKey)
        let memberRunning = memberUnit.environment.time.activity.root("test.member") { await memberRuntime.run() }
        await recorder.waitForOwning()
        await world.time.settle()
        let hosty = try InProcessPeer(connection: world.server, account: try world.model.registerUser("hosty"))
        try await hosty.uploadKeys()
        let group = try await hosty.createRoom(inviting: [world.guest.userId, member.userId], encrypted: true)
        await world.time.settle()
        try await guestLaunch.join(group)
        let pair = GuestVerificationPair(
            world: world, guestLaunch: guestLaunch, memberUnit: memberUnit, memberRuntime: memberRuntime, memberRunning: memberRunning,
            memberKey: memberKey, member: member, group: group)
        try await pair.submitAsMember(MembershipCommand(room: group, action: .join(via: [])), lane: .serial(.room(group)))
        return pair
    }

    /// How the guest's store holds the member's master key (`identity_pin.state`); nil while it holds no pin of the
    /// member. A verification on a device without the user-signing key leaves it `verified` with no signature.
    func guestPinOfMember() async throws -> PinState? {
        let member = member.userId
        return try await guestLaunch.owner().readers.read { snapshot throws(StoreFailure) -> PinState? in
            guard case .interned(let nid) = try snapshot.lookup(member), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return pin.state
        }.value
    }

    /// The paths of `requests` that upload signatures or cross-signing keys.
    static func signingUploads(in requests: [ServerRequest]) -> [String] {
        requests.filter { $0.path.contains("/keys/signatures/upload") || $0.path.contains("/keys/device_signing/upload") }.map(\.path)
    }

    /// The paths of `requests` that send an event into the group room.
    func groupSends(in requests: [ServerRequest]) -> [String] {
        requests.filter { $0.method == .put && $0.path.contains("/rooms/\(GuestWorld.segment(group))/send/") }.map(\.path)
    }

    /// One flow started by `initiator` with `.user(other)`, driven to its end through both sides' commands.
    func verify(initiatedBy initiator: GuestVerificationSide) async throws -> GuestSasEnd {
        let responder: GuestVerificationSide = initiator == .guest ? .member : .guest
        let target: UserId = initiator == .guest ? member.userId : world.guest.userId
        let started = try await flows(of: initiator).map(\.id)
        let answered = try await flows(of: responder).map(\.id)
        try await submit(VerificationCommand.start(.user(target)), as: initiator)
        let initiatorFlow = try await newFlow(of: initiator, excluding: started)
        let responderFlow = try await newFlow(of: responder, excluding: answered)
        let requested = try await flow(responderFlow, of: responder)
        try await submit(VerificationCommand.act(responderFlow, .accept), as: responder)
        let ready = try await flow(initiatorFlow, of: initiator) { if case .ready = $0.phase { true } else { false } }
        try await submit(VerificationCommand.act(initiatorFlow, .startSas), as: initiator)
        let comparing = [
            try await flow(initiatorFlow, of: initiator) { Self.decimals(of: $0) != nil },
            try await flow(responderFlow, of: responder) { Self.decimals(of: $0) != nil },
        ]
        try await submit(VerificationCommand.act(initiatorFlow, .confirmSas), as: initiator)
        try await submit(VerificationCommand.act(responderFlow, .confirmSas), as: responder)
        let ends = [try await flow(initiatorFlow, of: initiator, until: Self.isDone), try await flow(responderFlow, of: responder, until: Self.isDone)]
        return GuestSasEnd(
            transports: ends.map(\.transport), decimals: comparing.map(Self.decimals), verified: ends.map(Self.isVerified),
            guestMethods: Self.guestMethods(initiator: initiator, ready: ready, requested: requested))
    }

    /// One request-less start (`VerificationTarget.legacyDevice`) by `initiator` to the other side's device, driven to
    /// its end through both sides' commands: the responder accepts the start, then both confirm the numbers. The SAS
    /// methods are fixed to `m.sas.v1` by the start itself, so the end's `guestMethods` is that.
    func verifyWithoutRequest(initiatedBy initiator: GuestVerificationSide) async throws -> GuestSasEnd {
        let responder: GuestVerificationSide = initiator == .guest ? .member : .guest
        let target: VerificationTarget =
            initiator == .guest ? .legacyDevice(member.userId, member.deviceId) : .legacyDevice(world.guest.userId, world.guest.deviceId)
        let started = try await flows(of: initiator).map(\.id)
        let answered = try await flows(of: responder).map(\.id)
        try await submit(VerificationCommand.start(target), as: initiator)
        let initiatorFlow = try await newFlow(of: initiator, excluding: started)
        let responderFlow = try await newFlow(of: responder, excluding: answered)
        try await submit(VerificationCommand.act(responderFlow, .accept), as: responder)
        let comparing = [
            try await flow(initiatorFlow, of: initiator) { Self.decimals(of: $0) != nil },
            try await flow(responderFlow, of: responder) { Self.decimals(of: $0) != nil },
        ]
        try await submit(VerificationCommand.act(initiatorFlow, .confirmSas), as: initiator)
        try await submit(VerificationCommand.act(responderFlow, .confirmSas), as: responder)
        let ends = [try await flow(initiatorFlow, of: initiator, until: Self.isDone), try await flow(responderFlow, of: responder, until: Self.isDone)]
        return GuestSasEnd(
            transports: ends.map(\.transport), decimals: comparing.map(Self.decimals), verified: ends.map(Self.isVerified), guestMethods: [.sasV1])
    }

    /// The methods the guest offered, as the member's flow read them off the wire: from the guest's `ready` when the
    /// member started (the member's flow at `ready`), or from the guest's request when the guest started (the member's
    /// flow as it arrived, at `requested`).
    private static func guestMethods(initiator: GuestVerificationSide, ready: FlowSummary, requested: FlowSummary) -> [VerificationMethod] {
        switch (initiator, ready.phase, requested.phase) {
        case (.member, .ready(let info), _): info.theirMethods
        case (.guest, _, .requested(let info)): info.theirMethods
        default: []
        }
    }

    /// Submits `payload` on the independent lane as `side`'s window does and returns once both runtimes settled.
    private func submit<Payload: CommandPayload>(_ payload: Payload, as side: GuestVerificationSide) async throws {
        switch side {
        case .guest: try await guestLaunch.submit(payload, lane: .independent)
        case .member: try await submitAsMember(payload, lane: .independent)
        }
    }

    /// Submits `payload` on `lane` into the member's owner and returns once both runtimes settled.
    func submitAsMember<Payload: CommandPayload>(_ payload: Payload, lane: Lane) async throws {
        guard let owner = await memberRuntime.coordinator.runtime(of: memberKey) else {
            throw GuestWorldError.notOwned
        }
        _ = try await owner.submitter.submit(try Command(payload, lane: lane, origin: .ui))
        _ = try await owner.owner.importer.importPending()
        await world.time.settle()
    }

    /// Every flow `side`'s store holds.
    private func flows(of side: GuestVerificationSide) async throws -> [FlowSummary] {
        let owner: AccountRuntime
        let device: OwnDevice
        switch side {
        case .guest:
            owner = try await guestLaunch.owner()
            device = OwnDevice(user: world.guest.userId, device: world.guest.deviceId, account: world.key)
        case .member:
            guard let found = await memberRuntime.coordinator.runtime(of: memberKey) else {
                throw GuestWorldError.notOwned
            }
            owner = found
            device = OwnDevice(user: member.userId, device: member.deviceId, account: memberKey)
        }
        let reader = VerificationFlowReader(device: device)
        return try await owner.readers.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.value
    }

    /// The one flow of `side` not in `excluding`, once `side`'s store holds it.
    private func newFlow(of side: GuestVerificationSide, excluding: [FlowID]) async throws -> FlowID {
        let found = try await driven { try await flows(of: side).first { !excluding.contains($0.id) } }
        guard let found else {
            throw GuestVerificationError.noNewFlow
        }
        return found.id
    }

    /// Flow `id` of `side`, once `reached` holds for it (or as it stands after the last deadline step).
    private func flow(_ id: FlowID, of side: GuestVerificationSide, until reached: @Sendable (FlowSummary) -> Bool = { _ in true }) async throws
        -> FlowSummary
    {
        _ = try await driven { try await flows(of: side).first { $0.id == id && reached($0) } }
        guard let found = try await flows(of: side).first(where: { $0.id == id }) else {
            throw GuestVerificationError.flowGone
        }
        return found
    }

    /// What `read` finds, moving the clock to the next deadline while it finds nothing, at most `deadlineSteps` times:
    /// an in-room step is an encrypted send that waits within the sharing step's bound when its encryption ran before
    /// the room's device lists arrived (EI 1.17). Nothing when the last step found nothing.
    private func driven<Found: Sendable>(_ read: () async throws -> Found?) async throws -> Found? {
        for _ in 0..<Self.deadlineSteps {
            if let found = try await read() {
                return found
            }
            guard let deadline = world.time.nextDeadline else {
                return nil
            }
            await world.time.advance(by: deadline.after)
        }
        return try await read()
    }

    /// The most deadlines one step of a flow passes.
    static let deadlineSteps = 8

    /// The member opens a direct chat with the guest (`sync.openDM`), the guest joins it from its invite (the room the
    /// member's store lists as its direct chat with the guest), and both stores list it as their joined direct chat with
    /// the other; returns the room.
    func openDirectChat() async throws -> RoomId {
        try await submitAsMember(OpenDMCommand(user: world.guest.userId), lane: .independent)
        guard let invited = try await driven({ try await directChat(of: .member, presence: .joinedOrInvited) }) else {
            throw GuestVerificationError.noDirectChat(invited: nil, guest: nil, member: nil)
        }
        try await guestLaunch.join(invited)
        let guestChat = try await driven { try await directChat(of: .guest, presence: .joined) }
        let memberChat = try await driven { try await directChat(of: .member, presence: .joined) }
        guard guestChat == invited, memberChat == invited else {
            throw GuestVerificationError.noDirectChat(invited: invited, guest: guestChat, member: memberChat)
        }
        return invited
    }

    /// `side`'s direct chat with the other side among its rooms of `presence`, as the verification transport looks it up.
    private func directChat(of side: GuestVerificationSide, presence: DirectRoomPresence) async throws -> RoomId? {
        let owner: AccountRuntime
        let own: UserId
        let other: UserId
        switch side {
        case .guest:
            owner = try await guestLaunch.owner()
            own = world.guest.userId
            other = member.userId
        case .member:
            guard let found = await memberRuntime.coordinator.runtime(of: memberKey) else {
                throw GuestWorldError.notOwned
            }
            owner = found
            own = member.userId
            other = world.guest.userId
        }
        let lookup = try await owner.readers.read { snapshot throws(StoreFailure) in
            try DirectRooms.existing(with: other, account: own, presence: presence, in: snapshot)
        }.value
        guard case .existing(let room) = lookup else {
            return nil
        }
        return room
    }

    /// The three numbers a comparing flow shows.
    static func decimals(of flow: FlowSummary) -> [Int]? {
        guard case .sasComparing(let display) = flow.phase, let decimals = display.codes.decimals else {
            return nil
        }
        return [decimals.first, decimals.second, decimals.third]
    }

    /// Whether a flow ended, verified or not.
    static func isDone(_ flow: FlowSummary) -> Bool {
        if case .done = flow.phase {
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

    /// Quits both runtimes and stops the server.
    func end() async {
        await guestLaunch.quit()
        await memberRuntime.quit(.terminating)
        await memberRunning.value
        world.server.shutDown()
    }
}

/// Why a verification step could not go on.
enum GuestVerificationError: Error, Equatable {
    /// No new flow came.
    case noNewFlow
    /// The flow is no longer stored.
    case flowGone
    /// The guest and the member hold no direct chat with each other: the guest's invited one, and each side's joined
    /// one, as far as each was found.
    case noDirectChat(invited: RoomId?, guest: RoomId?, member: RoomId?)
}
