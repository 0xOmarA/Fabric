internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore

/// Reads the context of one transition from the store inside the transaction that applies it (EI 1.24): this
/// device's key, the peer user's listed devices with their cross-signing standing, the peer's keys, and what
/// this device holds.
enum FlowContextBuilder {
    /// The context of `identity`, or `nil` when the store holds no Olm account (a store before bootstrap).
    static func context(
        for identity: FlowIdentity, secrets: FlowSecrets, own: OwnDevice, methods: [VerificationMethod], in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> VerificationContext? {
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            return nil
        }
        return VerificationContext(
            flow: identity, own: OwnParty(user: own.user, device: own.device, deviceKey: account.secrets.signingKey.publicKey),
            peer: try peer(identity.peerUser, in: txn), standing: try standing(of: own, in: txn), secrets: secrets,
            supportedMethods: methods)
    }

    /// What the store holds about `user`: listed devices with their first keys, the valid master key, every
    /// cross-signing public key for the collision check, and whether a query of the user's list is due.
    static func peer(_ user: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PeerSnapshot {
        guard case .interned(let nid) = try txn.lookup(user) else {
            return PeerSnapshot(devices: [:], masterKey: nil, crossSigningKeys: [], listing: .answered)
        }
        var devices: [DeviceId: PeerDevice] = [:]
        for device in try DeviceStore.devices(of: nid, in: txn) {
            guard case .listed = device.listing, case .none = device.conflict else {
                continue
            }
            let signing: PeerSigning =
                switch try DeviceCrossSigning.verdict(for: device, owner: user, in: txn) {
                case .crossSigned: .crossSigned
                case .notCrossSigned: .notCrossSigned
                }
            devices[device.id] = PeerDevice(deviceKey: device.ed25519, signing: signing)
        }
        var keys: Set<String> = []
        for role in CrossSigningRole.allCases {
            if case .found(let key) = try CrossSigningKeys.key(role, of: nid, in: txn) {
                keys.insert(Base64.encode(key.publicKey))
            }
        }
        let master: Ed25519PublicKey? =
            switch try TrustGraph.validMaster(of: nid, in: txn) {
            case .found(let key): key
            case .confirmedAbsent: nil
            }
        return PeerSnapshot(devices: devices, masterKey: master, crossSigningKeys: keys, listing: try listing(of: nid, in: txn))
    }

    /// `queryDue` while the user's list is followed and the query loop will ask for it (`neverQueried`, `dirty`);
    /// `answered` once it is fresh, while its server fails, and for a user nobody follows.
    private static func listing(of user: UserNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PeerListing {
        guard case .found(let record) = try TrackedUserStore.user(user, in: txn), case .tracked = record.tracking else {
            return .answered
        }
        switch record.listState {
        case .neverQueried, .dirty: return .queryDue
        case .fresh, .failing: return .answered
        }
    }

    /// What this device holds: trust in the own master key, the self-signing and user-signing keys matching the
    /// published ones, and what it knows of the server's backup version (read, not read yet, or absent).
    static func standing(of own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnStanding {
        let backup: BackupKnowledge =
            switch try BackupStateStore.current(in: txn).version {
            case .known: .versionKnown
            case .neverRead: .notYetRead
            case .confirmedAbsent: .noVersion
            }
        return OwnStanding(
            ownMaster: try TrustGraph.ownMaster(of: own, in: txn), selfSigning: try holding(.selfSigning, own: own, in: txn),
            userSigning: try holding(.userSigning, own: own, in: txn), backup: backup)
    }

    /// Whether this device can act as a verifier of own devices (C70; EI 1.24, element-web#25720,
    /// element-meta#2642): it must hold the self-signing key matching the published one, and it must itself be
    /// verified, cross-signed by the current self-signing key under a master key it trusts. Either alone is not
    /// enough: a verified device without the self-signing key could verify a new device but never hand it the
    /// secrets or sign it, and a device holding a key nobody verified it under is not trusted to vouch.
    static func isVerifier(_ own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .held = try holding(.selfSigning, own: own, in: txn), case .trusted = try TrustGraph.ownMaster(of: own, in: txn),
            case .interned(let nid) = try txn.lookup(own.user), case .found(let device) = try DeviceStore.device(own.device, of: nid, in: txn)
        else {
            return false
        }
        return try DeviceCrossSigning.verdict(for: device, owner: own.user, in: txn) == .crossSigned
    }

    /// Whether the private key of a cross-signing `role` is held and matches the published valid key.
    private static func holding(_ usage: PrivateKeyUsage, own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> KeyHolding
    {
        guard let role = usage.crossSigningRole, case .interned(let nid) = try txn.lookup(own.user),
            case .found(let held) = try PrivateKeyStore.key(usage, in: txn),
            case .found(let published) = try CrossSigningKeys.key(role, of: nid, in: txn), published.validity == .valid,
            held.publicKey == published.publicKey
        else {
            return .notHeld
        }
        return .held
    }
}
