import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol

/// One side of a simulated verification: its identity, keys and standing, and its flow state, driven only through
/// the pure machine (`VerificationFlowState.applying`), as the service drives it, without a store.
struct MachineParty {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The device's Ed25519 key.
    let deviceKey: Ed25519PublicKey
    /// The user's master key.
    let master: Ed25519PublicKey
    /// The flow's secrets.
    let secrets: FlowSecrets
    /// The flow as fixed so far.
    var identity: FlowIdentity
    /// The machine state.
    var state: VerificationFlowState
    /// What the party knows about the peer; a test changes it as a `/keys/query` answer would.
    var peer: PeerSnapshot
    /// What the party holds.
    let standing: OwnStanding

    /// The context of the next transition.
    var context: VerificationContext {
        VerificationContext(
            flow: identity, own: OwnParty(user: user, device: device, deviceKey: deviceKey), peer: peer, standing: standing, secrets: secrets,
            supportedMethods: VerificationMachine.supportedMethods)
    }

    /// Applies `input` and keeps the peer device and keys the transition fixed; returns the transition.
    mutating func apply(_ input: VerificationInput) -> VerificationTransition {
        let step = state.applying(input, context: context)
        state = step.state
        if let fixed = step.transition.fixedPeer {
            identity = FlowIdentity(
                id: identity.id, transport: identity.transport, role: identity.role, peerUser: identity.peerUser, peerDevice: fixed.device,
                pinned: fixed.keys ?? identity.pinned)
        }
        return step.transition
    }

    /// The messages `peer`'s transition sends, as this party receives them.
    func outgoingFrom(_ peer: MachineParty, _ transition: VerificationTransition) -> [PeerMessage] {
        peer.outgoing(transition)
    }

    /// The messages a transition's effects send to the peer, as the peer receives them.
    func outgoing(_ transition: VerificationTransition) -> [PeerMessage] {
        transition.effects.compactMap { effect in
            guard case .send(let body, _) = effect else {
                return nil
            }
            let content = VerificationContent(route: .toDevice(transactionId: identity.id.rawValue), body: body).jsonValue()
            return PeerMessage(sender: user, device: body.senderDevice, body: body, canonicalContent: (try? CanonicalJSON.encode(content)) ?? [])
        }
    }
}

/// The device a framework message names.
extension VerificationBody {
    /// `from_device` of a request, ready or start.
    var senderDevice: DeviceId? {
        switch self {
        case .request(let request): request.fromDevice
        case .ready(let ready): ready.fromDevice
        case .start(let start): start.fromDevice
        case .accept, .key, .mac, .done, .cancel: nil
        }
    }
}

/// The keys of one simulated user and device.
struct PartyKeys {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The device key.
    let deviceKey: Ed25519PrivateKey
    /// The master key.
    let master: Ed25519PrivateKey

    /// Keys from their parts.
    init(user: UserId, device: DeviceId, deviceKey: Ed25519PrivateKey, master: Ed25519PrivateKey) {
        self.user = user
        self.device = device
        self.deviceKey = deviceKey
        self.master = master
    }

    /// Fresh keys for `user` on `device` drawn from `generator`.
    init(user: String, device: String, using generator: inout SplitMix) throws {
        self.user = try UserId(user)
        self.device = try DeviceId(device)
        deviceKey = try Ed25519PrivateKey.generate(using: &generator)
        master = try Ed25519PrivateKey.generate(using: &generator)
    }
}

/// A deterministic random source for the simulations (SplitMix64).
struct SplitMix: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator starting at `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
