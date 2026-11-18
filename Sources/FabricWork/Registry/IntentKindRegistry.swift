internal import FabricCore
package import FabricJSON
package import FabricStore

/// The intent kinds one account's runtime knows, checked at registration (backbone 4.3, lint L13).
///
/// `AccountRuntime` (PN) registers every owner's kinds before the engine starts (backbone 10.3). Registration
/// refuses a kind whose `userParking` is `.mayPark` in a lane whose `LaneClass` is `.automatic`, so nothing
/// that every outbound operation waits for can sit behind a dismissed password prompt (attack R1-IC-02).
/// A stored row whose kind, step or payload version this registry does not know is foreign: never run and
/// never written by this build (attack R3-INTEGRITY-10).
///
/// ```swift
/// var kinds = IntentKindRegistry()
/// try kinds.register(SendRoomEventKind(sender: sender, encryption: encryption))
/// ```
package struct IntentKindRegistry: Sendable {
    /// Registered kinds by identifier.
    private var kinds: [IntentKindID: RegisteredKind] = [:]

    /// An empty registry.
    package init() {}

    /// Registers a kind after the checks of backbone 4.3.
    package mutating func register<Kind: IntentKind>(_ kind: Kind) throws(IntentRegistrationError) {
        guard kinds[Kind.id] == nil else {
            throw .duplicateKind(Kind.id)
        }
        guard !Kind.permittedLanes.isEmpty else {
            throw .noPermittedLane(Kind.id)
        }
        let holds = Kind.permittedLanes.contains { lane in
            if case .hold = Kind.connectivityBound(on: lane) { true } else { false }
        }
        if holds, case .never = Kind.userParking {
            throw .boundKindNeverParks(Kind.id)
        }
        if case .mayPark = Kind.userParking {
            let automatic = Kind.permittedLanes.filter { lane in
                switch lane.ordering {
                case .serial(.automatic): true
                case .serial(.userInteractive), .independent: false
                }
            }
            if let lane = LaneKind.allCases.first(where: automatic.contains) {
                throw .mayParkKindOnAutomaticLane(Kind.id, lane)
            }
        }
        let versions: PayloadVersionRange
        do {
            versions = try PayloadVersionRange(Kind.payloadVersions)
        } catch {
            throw .invalidPayloadVersions(Kind.id, error)
        }
        kinds[Kind.id] = RegisteredKind(behaviour: KindBox(kind: kind), versions: versions)
    }

    /// The identifiers of every registered kind.
    package var registeredKinds: Set<IntentKindID> { Set(kinds.keys) }

    /// This registry with the registered kind `id` declaring `versions` instead of its own (CR-W10-3-1), for a
    /// composition that stands in for another release of the same kinds (`FabricRuntime.RegistrationRelease`, BB-A30):
    /// rows of the kind are then written at `versions.current` and every version of the range is decoded with the
    /// kind's own decoder, so a build of the kind's declared versions treats those rows as foreign
    /// (`ForeignRowReason.unknownPayloadVersion`) and leaves them and their lane waiting, as a released older build
    /// would. Production compositions never call it.
    package func redeclaring(_ id: IntentKindID, versions: DeclaredPayloadVersions) throws(RegistryVariantError) -> IntentKindRegistry {
        guard let registered = kinds[id] else {
            throw .intentKindNotRegistered(id)
        }
        let range: PayloadVersionRange
        do {
            range = try PayloadVersionRange(versions)
        } catch {
            throw .invalidPayloadVersions(id, error)
        }
        var copy = self
        copy.kinds[id] = RegisteredKind(behaviour: registered.behaviour, versions: range)
        return copy
    }

    /// Decodes a payload of a released kind and version the way the engine would, for `IntentFixtureTests`:
    /// every released kind and version must still decode in CI (backbone 4.2, DC 5.6).
    package func decodeFixture(kind id: IntentKindID, version: PayloadVersion, payload: [UInt8]) -> FixtureDecoding {
        guard let registered = kinds[id] else {
            return .unknownKind
        }
        guard registered.versions.reads(version) else {
            return .unknownVersion
        }
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(payload)
        } catch {
            return .malformed(StoredReasonText.violation("work.fixture.grammar"))
        }
        do {
            return .decoded(try registered.behaviour.decodePayload(document.root, version: version).value)
        } catch {
            return .malformed(error)
        }
    }

    /// The registered kind with `id`, if any.
    func kind(_ id: IntentKindID) -> RegisteredKind? {
        kinds[id]
    }

    /// Whether this build may run and write a stored row (attack R3-INTEGRITY-10).
    func compatibility(of header: IntentHeader) -> RowCompatibility {
        guard let registered = kinds[header.kind] else {
            return .foreign(.unknownKind)
        }
        guard registered.versions.reads(header.payloadVersion) else {
            return .foreign(.unknownPayloadVersion)
        }
        guard let placement = registered.behaviour.placement(ofStep: header.step) else {
            return .foreign(.unknownStep)
        }
        switch (header.parkReason, header.terminalReason) {
        case (.unreadable, _), (_, .unreadable):
            return .foreign(.unreadableReason)
        case (.absent, .absent), (.absent, .known), (.known, .absent), (.known, .known):
            return .known(registered, placement)
        }
    }
}

/// One registered kind with its validated payload versions.
struct RegisteredKind: Sendable {
    /// The erased kind.
    let behaviour: any ErasedIntentKind
    /// The versions it reads and writes.
    let versions: PayloadVersionRange
}

/// Whether this build may touch a stored intent row.
enum RowCompatibility: Sendable {
    /// Known kind, step and version: run and written normally.
    case known(RegisteredKind, StepPlacement)
    /// Written by a build that knows more: neither run nor written; its lane and dependents wait.
    case foreign(ForeignRowReason)
}

/// The result of decoding a payload fixture.
package enum FixtureDecoding: Sendable {
    /// The payload decoded into the kind's payload type.
    case decoded(any IntentPayload)
    /// The kind is not registered.
    case unknownKind
    /// The version is outside the kind's readable range.
    case unknownVersion
    /// The bytes did not decode at that version.
    case malformed(JSONDecodingError)
}

/// Why a row is foreign to this build.
package enum ForeignRowReason: Sendable, Hashable {
    /// The kind is not registered.
    case unknownKind
    /// The payload version is outside the kind's readable range.
    case unknownPayloadVersion
    /// The step raw value is not one of the kind's steps.
    case unknownStep
    /// A reason column holds text this build cannot read.
    case unreadableReason
}

/// Why a kind could not be registered.
package enum IntentRegistrationError: Error, Sendable, Equatable {
    /// Another kind already uses this identifier.
    case duplicateKind(IntentKindID)
    /// The kind declares no lane.
    case noPermittedLane(IntentKindID)
    /// A kind that may park on the user declares an automatic lane (lint L13, attack R1-IC-02).
    case mayParkKindOnAutomaticLane(IntentKindID, LaneKind)
    /// A kind with a connectivity bound declares that it never parks on the user, though the bound holds it for them.
    case boundKindNeverParks(IntentKindID)
    /// The kind's payload versions are not valid.
    case invalidPayloadVersions(IntentKindID, PayloadVersionRangeError)
}
