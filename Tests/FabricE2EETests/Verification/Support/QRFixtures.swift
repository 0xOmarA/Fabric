import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime

/// A QR code as another client builds it, byte by byte from the spec's "QR code format" (the string `MATRIX`, version
/// `0x02`, the mode, the flow ID with its big-endian two-byte length, the two 32-byte keys, the shared secret), so the
/// tests never check Fabric's decoder against Fabric's own encoder.
enum SpecQRPayload {
    /// The payload of a code in `mode` for `flowId` carrying `first`, `second` and `secret`.
    static func bytes(mode: UInt8, flowId: String, first: Ed25519PublicKey, second: Ed25519PublicKey, secret: [UInt8]) -> [UInt8] {
        let flow = Array(flowId.utf8)
        let length = [UInt8(truncatingIfNeeded: flow.count >> 8), UInt8(truncatingIfNeeded: flow.count)]
        return Array("MATRIX".utf8) + [0x02, mode] + length + flow + first.bytes + second.bytes + secret
    }

    /// The shared secret the other client put in its code.
    static let secret: [UInt8] = [0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58]
}

/// Machines of one user's two devices for self-verification (spec "QR codes" modes 0x01 and 0x02).
enum OwnDeviceFixtures {
    /// The two devices of alice: one that trusts the master key and holds the private keys, and a new one that only
    /// knows the master key as published.
    struct Devices {
        /// The trusted device.
        let trusted: PartyKeys
        /// The new device.
        let new: PartyKeys
    }

    /// Alice's trusted device `OLDDEV` and new device `NEWDEV` under one master key.
    static func devices(using generator: inout SplitMix64) throws -> Devices {
        let user = try UserId("@alice:fabric.test")
        let master = try Ed25519PrivateKey.generate(using: &generator)
        return Devices(
            trusted: PartyKeys(user: user, device: try DeviceId("OLDDEV"), deviceKey: try Ed25519PrivateKey.generate(using: &generator), master: master),
            new: PartyKeys(user: user, device: try DeviceId("NEWDEV"), deviceKey: try Ed25519PrivateKey.generate(using: &generator), master: master))
    }

    /// The trusted device answering the new device's request, in `phase`.
    static func trustedParty(_ devices: Devices, phase: VerificationPhase, using generator: inout SplitMix64) throws -> MachineParty {
        try party(
            devices.trusted, other: devices.new, role: .responder, peerDevice: devices.new.device,
            standing: OwnStanding(ownMaster: .trusted(devices.trusted.master.publicKey), selfSigning: .held, userSigning: .held, backup: .noVersion),
            phase: phase, using: &generator)
    }

    /// The new device that asked the trusted one, in `phase`, knowing `backup` of the server's backup version.
    static func newParty(_ devices: Devices, phase: VerificationPhase, backup: BackupKnowledge = .noVersion, using generator: inout SplitMix64) throws
        -> MachineParty
    {
        try party(
            devices.new, other: devices.trusted, role: .initiator, peerDevice: nil,
            standing: OwnStanding(ownMaster: .untrusted(devices.new.master.publicKey), selfSigning: .notHeld, userSigning: .notHeld, backup: backup),
            phase: phase, using: &generator)
    }

    /// The new device's request to the trusted one, as each side holds it, and the two machines after the trusted
    /// device accepted it and the new device (knowing `newDeviceBackup` of the backup version) took its ready.
    static func readyPair(_ devices: Devices, newDeviceBackup: BackupKnowledge = .noVersion, using generator: inout SplitMix64) throws -> ReadyPair {
        var new = try newParty(devices, phase: MachineFixtures.sentRequest(to: [devices.trusted.device]), backup: newDeviceBackup, using: &generator)
        let received = VerificationPhase.requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: VerificationMachine.supportedMethods, targets: [],
                origin: .received(requestedAt: 1), buffered: []))
        var trusted = try trustedParty(devices, phase: received, using: &generator)
        let ready = trusted.apply(.action(.accept))
        for message in new.outgoingFrom(trusted, ready) {
            _ = new.apply(.message(message))
        }
        return ReadyPair(trusted: trusted, new: new)
    }

    /// Both devices in `ready`.
    struct ReadyPair {
        /// The trusted device.
        var trusted: MachineParty
        /// The new device.
        var new: MachineParty
    }

    /// One device's machine in a flow with its other device.
    private static func party(
        _ keys: PartyKeys, other: PartyKeys, role: FlowRole, peerDevice: DeviceId?, standing: OwnStanding, phase: VerificationPhase,
        using generator: inout SplitMix64
    ) throws -> MachineParty {
        MachineParty(
            user: keys.user, device: keys.device, deviceKey: keys.deviceKey.publicKey, master: keys.master.publicKey,
            secrets: FlowSecrets(ephemeral: try Curve25519PrivateKey.generate(using: &generator), qrSecret: QRSharedSecret.generate(using: &generator)),
            identity: FlowIdentity(id: try FlowID("$flow:fabric.test"), transport: .toDevice, role: role, peerUser: other.user, peerDevice: peerDevice, pinned: nil),
            state: VerificationFlowState(phase: phase, seen: []),
            peer: PeerSnapshot(
                devices: [other.device: PeerDevice(deviceKey: other.deviceKey.publicKey, signing: .crossSigned)], masterKey: keys.master.publicKey,
                crossSigningKeys: [keys.master.publicKey.base64]),
            standing: standing)
    }
}
