package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore

/// The store identity a rollback marker names: the store's 16-byte ID as 32 lowercase hexadecimal digits
/// (EI 1.7 `{store_id, watermark, v: 1}`).
///
/// One fixed spelling, because DC 13.3's precondition compares `store_id` byte for byte: a marker written by
/// this store must read back as this store whichever process or build wrote it.
///
/// ```swift
/// let store = MarkerStoreIdentity(try txn.storeMeta().storeID)
/// store.text // "00112233445566778899aabbccddeeff"
/// ```
package struct MarkerStoreIdentity: Sendable, Hashable {
    /// The 32 lowercase hexadecimal digits.
    package let text: String

    /// The marker spelling of `store`.
    package init(_ store: StoreID) {
        let digits = Array("0123456789abcdef".unicodeScalars)
        var scalars = String.UnicodeScalarView()
        for byte in store.bytes {
            scalars.append(digits[Int(byte >> 4)])
            scalars.append(digits[Int(byte & 0x0F)])
        }
        text = String(scalars)
    }

    /// Wraps text already checked to be 32 lowercase hexadecimal digits.
    init(validatedText text: String) {
        self.text = text
    }
}

/// Why `e2ee.confirmIdentity` retires the store: the marker's precondition failed against the latest server
/// copy (EI 1.7). FabricRuntime records it in the registry as `RetirementReason.storeIdentityConflict` or
/// `.rolledBack(.serverAhead)`; FabricE2EE cannot name FabricAccount's type (both sit at layer 4).
package enum MarkerRetirement: Sendable, Hashable, CaseIterable, JSONCodable {
    /// The marker for this device names another store, or is not a marker Fabric wrote at all: another store
    /// claims this device's identity, so this one must never produce outbound crypto again.
    case storeIdentityConflict
    /// The marker names this store at a higher watermark than the store holds: the store and its Keychain item
    /// were restored together to an older state (a snapshot revert) after the marker advanced.
    case serverAhead

    /// The reason a failed precondition against `latest` (the whole `app.fabric.rollback_markers` document)
    /// means for `device`'s `store`: the same store can only have failed by being behind; anything else, an entry of
    /// another store or one that is no marker, does not name this store.
    package init(latest: MarkerCopy, of device: DeviceId, store: MarkerStoreIdentity) {
        guard case .present(let document) = latest, case .present(let content) = RollbackMarkerDocument.entry(of: device.rawValue, in: document),
            case .named(let named) = Self.storeNamed(in: content), named.utf8.elementsEqual(store.text.utf8)
        else {
            self = .storeIdentityConflict
            return
        }
        self = .serverAhead
    }

    /// Decodes the reason's name.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.string() {
        case "storeIdentityConflict": self = .storeIdentityConflict
        case "serverAhead": self = .serverAhead
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.confirmIdentity.retirement")))
        }
    }

    /// Encodes the reason's name.
    package func jsonValue() -> JSONValue {
        .string(name)
    }

    /// The reason's name, for payloads and logs.
    package var name: String {
        switch self {
        case .storeIdentityConflict: "storeIdentityConflict"
        case .serverAhead: "serverAhead"
        }
    }

    /// The store a marker's content names, read with the wire model so a document missing any of the three
    /// members is no marker.
    private static func storeNamed(in content: JSONObject) -> NamedStore {
        do {
            let marker = try RollbackMarker(json: try JSONDocument.parse(JSONValue.object(content).encoded()).root)
            return .named(marker.storeId)
        } catch {
            return .notAMarker
        }
    }
}

/// Records a marker retirement outside the store, in the account registry (EI 1.7: retirement is set in the
/// registry, never in the store). FabricRuntime implements it over FabricAccount's `AccountRetirement`;
/// FabricE2EE cannot import FabricAccount (both sit at layer 4), so the contract is declared here (backbone G2).
///
/// A recording must be idempotent: the kind's `retire` step repeats it after a kill or a failed attempt until
/// it reports `.recorded`, and an account already retired counts as recorded.
///
/// ```swift
/// struct RegistryRetirements: GateRetirementSink {
///     func record(_ reason: MarkerRetirement) async -> RetirementRecording { ... AccountRetirement.retire ... }
/// }
/// ```
package protocol GateRetirementSink: Sendable {
    /// Moves the account to `retired` for `reason`, or reports why that could not be written now.
    func record(_ reason: MarkerRetirement) async -> RetirementRecording
}

/// Whether a retirement reached the registry.
package enum RetirementRecording: Sendable, Equatable {
    /// The registry shows the account retired (now or already).
    case recorded
    /// The registry could not be written now; the step is retried under the kind's policy.
    case notRecorded
}

/// The store a marker document names.
private enum NamedStore {
    /// The `store_id` of a decodable marker.
    case named(String)
    /// The document lacks one of the marker's members.
    case notAMarker
}
