package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricStore

/// Where a copy of a Megolm session came from; authenticity derives from it at read time (EI 1.21, E4, C60).
///
/// Stored as `inbound_megolm.provenance` (the case's `SessionProvenanceKind`) and `provenance_ref` (the case's
/// payload as JSON): `direct` and `forwarded` hold the `SenderEvidence` form, `historyBundle` holds
/// `{"inviter": id}`, `backup` holds `{"version": v}`, `imported` holds `{"source": "keyExport"}` or
/// `{"source": "retiredStore"}`, and `ownOutbound` holds `{}`.
///
/// ```swift
/// let copy = InboundCopy(state: state, room: room, sender: sender, provenance: .backup(version), sharedHistory: .shared)
/// ```
package enum SessionProvenance: Sendable, Hashable {
    /// `m.room_key` over an Olm channel from the creating device.
    case direct(SenderEvidence)
    /// Created by this device.
    case ownOutbound
    /// Forwarded by an own, cross-signed device in answer to Fabric's request.
    case forwarded(by: SenderEvidence)
    /// Received in a history bundle from the inviter (S6).
    case historyBundle(inviter: UserId)
    /// Restored from the server-side backup (unauthenticated by design until MSC4048).
    case backup(BackupVersion)
    /// Imported from a key export file or a retired store.
    case imported(ImportSource)

    /// The persisted kind of the case.
    package var kind: SessionProvenanceKind {
        switch self {
        case .direct: .direct
        case .ownOutbound: .ownOutbound
        case .forwarded: .forwarded
        case .historyBundle: .historyBundle
        case .backup: .backup
        case .imported: .imported
        }
    }

    /// Whether the copy authenticates its creator: a direct key or this device's own session. Only such a copy
    /// may upgrade another's provenance (EI 1.21).
    package var isAuthenticated: Bool {
        switch self {
        case .direct, .ownOutbound: true
        case .forwarded, .historyBundle, .backup, .imported: false
        }
    }

    /// The stored kind and payload.
    package var stored: StoredProvenance {
        let payload: JSONValue =
            switch self {
            case .direct(let evidence), .forwarded(let evidence): evidence.jsonValue()
            case .ownOutbound: .object(JSONObject())
            case .historyBundle(let inviter): ["inviter": inviter.jsonValue()]
            case .backup(let version): ["version": .string(version.rawValue)]
            case .imported(let source): ["source": .string(source.wire)]
            }
        return StoredProvenance(kind: kind, payload: ProvenancePayload(bytes: payload.encoded()))
    }

    /// The provenance a stored kind and payload describe; a payload that does not decode is `corruptRow`.
    package init(stored: StoredProvenance) throws(StoreFailure) {
        do {
            let root = try JSONDocument.parse(stored.payload.bytes).root
            switch stored.kind {
            case .direct: self = .direct(try SenderEvidence(json: root))
            case .ownOutbound: self = .ownOutbound
            case .forwarded: self = .forwarded(by: try SenderEvidence(json: root))
            case .historyBundle: self = .historyBundle(inviter: try root.decode(UserId.self, at: "inviter"))
            case .backup: self = .backup(try BackupVersion(try root.decode(String.self, at: "version")))
            case .imported: self = .imported(try ImportSource(wire: try root.decode(String.self, at: "source")))
            }
        } catch {
            throw .corruptRow(RowLocation(module: .e2ee, column: "inbound_megolm.provenance_ref", defect: .outOfRange))
        }
    }
}

/// A server-side key backup version (`GET /room_keys/version`'s `version`).
package struct BackupVersion: Sendable, Hashable {
    /// The version text.
    package let rawValue: String

    /// A version; the text must not be empty.
    package init(_ rawValue: String) throws(JSONDecodingError) {
        guard !rawValue.isEmpty else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.backupVersion.empty")))
        }
        self.rawValue = rawValue
    }
}

/// Where an imported session came from (EI 1.31, 1.11 salvage).
package enum ImportSource: Sendable, Hashable {
    /// A key export file the user chose.
    case keyExport
    /// The store of a retired account on this Mac.
    case retiredStore

    /// The stored text.
    var wire: String {
        switch self {
        case .keyExport: "keyExport"
        case .retiredStore: "retiredStore"
        }
    }

    /// The source a stored text names.
    init(wire: String) throws(JSONDecodingError) {
        switch wire {
        case "keyExport": self = .keyExport
        case "retiredStore": self = .retiredStore
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.importSource")))
        }
    }
}

/// Decoding of the evidence's JSON form (`SenderEvidence` documents it).
extension SenderEvidence {
    /// Decodes `{"device": id, "curve": b64, "ed": b64}` or `{"pending": true, "curve": b64, "ed": b64}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let curve = try? Curve25519PublicKey(base64: try json.decode(String.self, at: "curve")),
            let ed = try? Ed25519PublicKey(base64: try json.decode(String.self, at: "ed"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.evidence.keys")))
        }
        switch json["device"] {
        case .some(let device): self = .device(try device.decode(DeviceId.self), curve25519: curve, ed25519: ed)
        case .none: self = .pendingDevice(curve25519: curve, claimedEd25519: ed)
        }
    }
}
