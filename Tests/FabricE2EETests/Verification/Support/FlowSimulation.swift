import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricTestTime

/// Two machines verifying each other (alice requests, bob answers) with every event order the scheduler draws:
/// the two directions interleave freely (each stays in order, as to-device messages of one sender do), any
/// delivered message can be delivered again at any time, and each side's user actions (accept, start, confirm)
/// happen whenever their phase allows, both starts included.
struct FlowSimulation {
    /// Who a message goes to.
    enum Side: Equatable {
        /// Alice, the requester.
        case alice
        /// Bob, the responder.
        case bob
    }

    /// Who presses start.
    enum Starter: CaseIterable {
        /// Alice only.
        case alice
        /// Bob only.
        case bob
        /// Both, as soon as each is ready (simultaneous starts).
        case both
    }

    /// One delivered message.
    struct Delivery {
        /// Its recipient.
        let to: Side
        /// The message.
        let message: PeerMessage
    }

    /// What a run ended with.
    struct Outcome {
        /// Alice's final phase.
        let alice: VerificationPhase
        /// Bob's final phase.
        let bob: VerificationPhase
        /// Alice's codes when she compared.
        let aliceCodes: SasCodes?
        /// Bob's codes when he compared.
        let bobCodes: SasCodes?
        /// Cancellations either side sent.
        let cancellations: Int
        /// Re-deliveries that changed a phase.
        let duplicatesThatChangedState: Int
        /// Re-deliveries made.
        let duplicatesDelivered: Int
        /// Alice's master key and device, which bob must have verified.
        let aliceKeys: VerifiedSubjects
        /// Bob's master key and device, which alice must have verified.
        let bobKeys: VerifiedSubjects
    }

    /// Alice.
    private var alice: MachineParty
    /// Bob, once the request reached him.
    private var bob: MachineParty?
    /// Messages on their way to alice.
    private var toAlice: [PeerMessage] = []
    /// Messages on their way to bob.
    private var toBob: [PeerMessage] = []
    /// Every delivery so far.
    private var delivered: [Delivery] = []
    /// Bob's keys and standing, used when the request creates his flow.
    private let bobKeys: PartyKeys
    /// Alice's keys.
    private let aliceKeys: PartyKeys
    /// Who presses start.
    private let starter: Starter
    /// Cancellations sent.
    private var cancellations = 0
    /// Duplicates that changed a phase.
    private var changedByDuplicate = 0
    /// Duplicates delivered.
    private var duplicates = 0
    /// Alice's codes.
    private var aliceCodes: SasCodes?
    /// Bob's codes.
    private var bobCodes: SasCodes?
    /// Actions already taken, by name.
    private var taken: Set<String> = []

    /// A simulation of a verification between two users who hold their user-signing keys and know each other's
    /// master keys; alice's request is on its way to bob.
    init(starter: Starter, using generator: inout SplitMix64) throws {
        aliceKeys = try PartyKeys(user: "@alice:fabric.test", device: "ALICEDEV", using: &generator)
        bobKeys = try PartyKeys(user: "@bob:fabric.test", device: "BOBDEV", using: &generator)
        self.starter = starter
        bobSecrets = try Self.secrets(using: &generator)
        let id = try FlowID("flow-\(generator.next())")
        alice = MachineParty(
            user: aliceKeys.user, device: aliceKeys.device, deviceKey: aliceKeys.deviceKey.publicKey, master: aliceKeys.master.publicKey,
            secrets: try Self.secrets(using: &generator),
            identity: FlowIdentity(id: id, transport: .toDevice, role: .initiator, peerUser: bobKeys.user, peerDevice: nil, pinned: nil),
            state: VerificationFlowState(
                phase: .requested(
                    RequestInfo(
                        ourMethods: VerificationMachine.supportedMethods, theirMethods: [], targets: [bobKeys.device], origin: .sentByUs,
                        buffered: [])),
                seen: []),
            peer: Self.snapshot(of: bobKeys), standing: Self.standing(of: aliceKeys))
        let request = VerificationBody.request(
            VerificationRequest(fromDevice: aliceKeys.device, methods: VerificationMachine.supportedMethods, timestamp: 1_000))
        toBob = alice.outgoing(
            VerificationTransition(
                phase: alice.state.phase, effects: [.send(request, to: .devices([bobKeys.device]))], fixedPeer: nil, disposition: .applied,
                progress: .progressed))
    }

    /// Bob's flow secrets, drawn up front so a run is determined by its seed.
    private let bobSecrets: FlowSecrets

    /// Runs until both flows are terminal and nothing is in flight, or `limit` steps passed.
    mutating func run(using generator: inout SplitMix64, limit: Int = 400) -> Outcome {
        for _ in 0..<limit {
            let choices = availableChoices()
            guard !choices.isEmpty else {
                break
            }
            perform(choices[Int(generator.next() % UInt64(choices.count))], using: &generator)
        }
        return Outcome(
            alice: alice.state.phase, bob: bob?.state.phase ?? .requested(RequestInfo(ourMethods: [], theirMethods: [], targets: [], origin: .sentByUs, buffered: [])),
            aliceCodes: aliceCodes, bobCodes: bobCodes, cancellations: cancellations, duplicatesThatChangedState: changedByDuplicate,
            duplicatesDelivered: duplicates,
            aliceKeys: VerifiedSubjects(user: aliceKeys.user, device: aliceKeys.device, masterKey: aliceKeys.master.publicKey),
            bobKeys: VerifiedSubjects(user: bobKeys.user, device: bobKeys.device, masterKey: bobKeys.master.publicKey))
    }

    /// What the scheduler may do next.
    private enum Choice {
        /// Deliver the next message to a side.
        case deliver(Side)
        /// Deliver an earlier message again.
        case duplicate
        /// A user action of a side.
        case act(Side, VerificationAction)
        /// Report the side's signature uploads confirmed.
        case confirmSignatures(Side)
    }

    /// The choices open now.
    private func availableChoices() -> [Choice] {
        var choices: [Choice] = []
        if !toAlice.isEmpty {
            choices.append(.deliver(.alice))
        }
        if !toBob.isEmpty {
            choices.append(.deliver(.bob))
        }
        if !delivered.isEmpty, duplicates < 12 {
            choices.append(.duplicate)
        }
        choices += actions(for: .alice, phase: alice.state.phase) + (bob.map { actions(for: .bob, phase: $0.state.phase) } ?? [])
        return choices
    }

    /// The user actions a side may take in `phase`, each at most once.
    private func actions(for side: Side, phase: VerificationPhase) -> [Choice] {
        let name = side == .alice ? "alice" : "bob"
        switch phase {
        case .requested where side == .bob && !taken.contains("\(name).accept"):
            return [.act(side, .accept)]
        case .ready where !taken.contains("\(name).start") && (starter == .both || (starter == .alice) == (side == .alice)):
            return [.act(side, .startSas)]
        case .sasComparing where !taken.contains("\(name).confirm"):
            return [.act(side, .confirmSas)]
        case .confirmingSignatures:
            return [.confirmSignatures(side)]
        default:
            return []
        }
    }

    /// Performs one choice.
    private mutating func perform(_ choice: Choice, using generator: inout SplitMix64) {
        switch choice {
        case .deliver(.alice):
            let message = toAlice.removeFirst()
            delivered.append(Delivery(to: .alice, message: message))
            route(apply(.message(message), on: .alice), from: .alice)
        case .deliver(.bob):
            let message = toBob.removeFirst()
            delivered.append(Delivery(to: .bob, message: message))
            route(apply(.message(message), on: .bob), from: .bob)
        case .duplicate:
            duplicates += 1
            let delivery = delivered[Int(generator.next() % UInt64(delivered.count))]
            let before = delivery.to == .alice ? alice.state.phase : bob?.state.phase
            let transition = apply(.message(delivery.message), on: delivery.to)
            let after = delivery.to == .alice ? alice.state.phase : bob?.state.phase
            if before != after || !transition.effects.isEmpty {
                changedByDuplicate += 1
            }
        case .act(let side, let action):
            taken.insert("\(side == .alice ? "alice" : "bob").\(Self.name(of: action))")
            route(apply(.action(action), on: side), from: side)
        case .confirmSignatures(let side):
            route(apply(.signaturesConfirmed([.peerMaster]), on: side), from: side)
        }
    }

    /// Applies an input to a side, creating bob's flow from alice's request the first time.
    private mutating func apply(_ input: VerificationInput, on side: Side) -> VerificationTransition {
        switch side {
        case .alice:
            let transition = alice.apply(input)
            aliceCodes = record(transition, codes: aliceCodes)
            return transition
        case .bob:
            guard var party = bob else {
                guard case .message(let message) = input, case .request(let request) = message.body else {
                    return VerificationTransition(phase: alice.state.phase, effects: [], fixedPeer: nil, disposition: .ignored(.notApplicable), progress: .unchanged)
                }
                bob = MachineParty(
                    user: bobKeys.user, device: bobKeys.device, deviceKey: bobKeys.deviceKey.publicKey, master: bobKeys.master.publicKey,
                    secrets: bobSecrets,
                    identity: FlowIdentity(
                        id: alice.identity.id, transport: .toDevice, role: .responder, peerUser: aliceKeys.user, peerDevice: request.fromDevice,
                        pinned: nil),
                    state: VerificationFlowState(
                        phase: .requested(
                            RequestInfo(
                                ourMethods: VerificationMachine.supportedMethods, theirMethods: request.methods, targets: [],
                                origin: .received(requestedAt: 1_000), buffered: [])),
                        seen: [MessageDigest(message)]),
                    peer: Self.snapshot(of: aliceKeys), standing: Self.standing(of: bobKeys))
                return VerificationTransition(phase: alice.state.phase, effects: [], fixedPeer: nil, disposition: .applied, progress: .progressed)
            }
            let transition = party.apply(input)
            bob = party
            bobCodes = record(transition, codes: bobCodes)
            return transition
        }
    }

    /// Counts the cancellations a side sends and returns the codes it shows (the first ones it showed).
    private mutating func record(_ transition: VerificationTransition, codes: SasCodes?) -> SasCodes? {
        defer { countCancellations(transition) }
        if case .sasComparing(let display) = transition.phase, codes == nil {
            return display.codes
        }
        return codes
    }

    /// Counts the cancellations a transition sends.
    private mutating func countCancellations(_ transition: VerificationTransition) {
        cancellations += transition.effects.filter { effect in
            if case .send(.cancel, _) = effect {
                return true
            }
            return false
        }.count
    }

    /// Queues what a side sent for the other side.
    private mutating func route(_ transition: VerificationTransition, from side: Side) {
        switch side {
        case .alice: toBob += alice.outgoing(transition)
        case .bob: toAlice += bob?.outgoing(transition) ?? []
        }
    }

    /// The name of an action, to take each at most once.
    private static func name(of action: VerificationAction) -> String {
        switch action {
        case .accept: "accept"
        case .startSas: "start"
        case .confirmSas: "confirm"
        default: "other"
        }
    }

    /// What one side knows about the other: its device, cross-signed, and its master key.
    private static func snapshot(of keys: PartyKeys) -> PeerSnapshot {
        PeerSnapshot(
            devices: [keys.device: PeerDevice(deviceKey: keys.deviceKey.publicKey, signing: .crossSigned)], masterKey: keys.master.publicKey,
            crossSigningKeys: [keys.master.publicKey.base64])
    }

    /// A side that trusts its own master key and holds its signing keys.
    private static func standing(of keys: PartyKeys) -> OwnStanding {
        OwnStanding(ownMaster: .trusted(keys.master.publicKey), selfSigning: .held, userSigning: .held, backup: .noVersion)
    }

    /// Flow secrets drawn from `generator`.
    private static func secrets(using generator: inout SplitMix64) throws -> FlowSecrets {
        FlowSecrets(ephemeral: try Curve25519PrivateKey.generate(using: &generator), qrSecret: QRSharedSecret.generate(using: &generator))
    }
}
