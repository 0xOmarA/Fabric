import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricTestTime

/// Single machines in a chosen phase for the rows of the transition table that one side decides alone.
enum MachineFixtures {
    /// Alice's keys.
    static func alice(using generator: inout SplitMix64) throws -> PartyKeys {
        try PartyKeys(user: "@alice:fabric.test", device: "ALICEDEV", using: &generator)
    }

    /// Bob's keys.
    static func bob(using generator: inout SplitMix64) throws -> PartyKeys {
        try PartyKeys(user: "@bob:fabric.test", device: "BOBDEV", using: &generator)
    }

    /// Alice in `phase` of a flow with `peer` (whose devices are `peerDevices`, all cross-signed), fixed on
    /// `peerDevice` with `pinned` keys.
    static func party(
        _ keys: PartyKeys, peer: PartyKeys, peerDevices: [DeviceId: Ed25519PublicKey]? = nil, role: FlowRole = .initiator,
        transport: FlowTransport = .toDevice, peerDevice: DeviceId?, pinned: PinnedKeys?, phase: VerificationPhase,
        using generator: inout SplitMix64
    ) throws -> MachineParty {
        let devices = (peerDevices ?? [peer.device: peer.deviceKey.publicKey]).mapValues { PeerDevice(deviceKey: $0, signing: .crossSigned) }
        return MachineParty(
            user: keys.user, device: keys.device, deviceKey: keys.deviceKey.publicKey, master: keys.master.publicKey,
            secrets: FlowSecrets(ephemeral: try Curve25519PrivateKey.generate(using: &generator), qrSecret: QRSharedSecret.generate(using: &generator)),
            identity: FlowIdentity(id: try FlowID("$flow:fabric.test"), transport: transport, role: role, peerUser: peer.user, peerDevice: peerDevice, pinned: pinned),
            state: VerificationFlowState(phase: phase, seen: []),
            peer: PeerSnapshot(devices: devices, masterKey: peer.master.publicKey, crossSigningKeys: [peer.master.publicKey.base64]),
            standing: OwnStanding(ownMaster: .trusted(keys.master.publicKey), selfSigning: .held, userSigning: .held, backup: .noVersion))
    }

    /// A message from `sender` carrying `body` in flow `id`.
    static func message(_ body: VerificationBody, from sender: UserId, flow id: FlowID) -> PeerMessage {
        let content = VerificationContent(route: .toDevice(transactionId: id.rawValue), body: body).jsonValue()
        return PeerMessage(sender: sender, device: body.senderDevice, body: body, canonicalContent: (try? CanonicalJSON.encode(content)) ?? [])
    }

    /// A requested phase this device sent to `targets`.
    static func sentRequest(to targets: [DeviceId]) -> VerificationPhase {
        .requested(
            RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [], targets: targets, origin: .sentByUs, buffered: []))
    }

    /// A ready phase in which both sides support every method.
    static var readyForEverything: VerificationPhase {
        .ready(ReadyInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: VerificationMachine.supportedMethods, shownCode: nil))
    }

    /// A SAS agreement of the accepting side with `mac` (the MAC checks do not depend on the side).
    static func agreement(mac: SasMacChoice) -> SasAgreement {
        SasAgreement(side: .accepter, keyAgreement: .curve25519HkdfSha256, mac: mac, shortCodes: [.decimal, .emoji], canonicalStart: [])
    }

    /// The `m.key.verification.mac` bob sends for `keys` (key ID and key text), MACed with `method`, over the
    /// secret of his ephemeral key and alice's.
    static func peerMac(
        keys: [MacKey], method: SasMacMethod, bobEphemeral: Curve25519PrivateKey, alice: MachineParty, bob: PartyKeys
    ) throws -> SasMac {
        let secret = try Sas.establish(bobEphemeral, alice.secrets.ephemeral.publicKey)
        let context = SasMacContext(
            senderUser: bob.user, senderDevice: bob.device, receiverUser: alice.user, receiverDevice: alice.device, flowId: alice.identity.id.rawValue)
        let entries = try keys.map { entry in
            KeyMapEntry(id: try KeyID(parsing: entry.id), value: Sas.mac(secret, method: method, context: context, keyId: entry.id, key: entry.key))
        }
        return SasMac(mac: KeyMap(entries: entries), keys: Sas.keyListMac(secret, method: method, context: context, keyIds: keys.map(\.id)))
    }
}

/// One key of a MAC message: its key ID and its text form.
struct MacKey {
    /// The key ID.
    let id: String
    /// The key as unpadded Base64.
    let key: String
}

/// The cancellation codes a transition sends.
extension VerificationTransition {
    /// Every code of a `send(.cancel)` effect, in order.
    var cancelCodes: [VerificationCancelCode] {
        effects.compactMap { effect in
            guard case .send(.cancel(let cancel), _) = effect else {
                return nil
            }
            return cancel.code.resolved
        }
    }
}
