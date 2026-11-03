/// How the server looks to Fabric in one case of a server-quirk test (ES 1.13.3, DC 6.10, docs/TESTING.md rule 7).
///
/// A test whose Fabric path decodes or reasons over what a proxy profile changes on purpose (state completeness and
/// legacy `state`, lazy members, duplicated or misplaced rooms and events, timestamps and age, optional key counts and
/// `/messages` `end`, the guest version gate) is tagged `.serverQuirks` and takes a face as its argument, so every
/// face is a case of the normal suite and no suite runs whole under one profile. The test's fixture applies the face to
/// its own proxy listener for Fabric's requests only (`apply(to:)`), so nio, the other counterparts and the test's
/// oracle requests still see tuwunel as it is, and a failure is Fabric's reaction to a server the spec allows.
///
/// ```swift
/// @Test(.tags(.serverQuirks), arguments: ServerFace.allCases)
/// func joinedRoomKeepsItsTimeline(face: ServerFace) async throws {
///     try await NetFixture.with(face: face) { net in ... }
/// }
/// ```
package enum ServerFace: String, CaseIterable, Sendable, CustomStringConvertible {
    /// tuwunel as it answers.
    case asIs
    /// Every optional field the spec lets a server omit is omitted, and `use_state_after` is dropped from `/sync`
    /// requests (`ProxyProfile.specMinimum`).
    case specMinimum
    /// Member events of users who sent none of a response's timeline events are removed (`ProxyProfile.lazyEverywhere`).
    case lazyEverywhere
    /// Duplicated events, rooms in two sections, timestamps ten years ahead and malformed items spliced into
    /// timelines (`ProxyProfile.hostile`).
    case hostile
    /// A federated sender's clock skew as PN-S17 states it: `unsigned.age` 70 s more and `origin_server_ts` 300 s
    /// earlier, the `Date` header left alone because it is the homeserver's own clock (`ProxyProfile.skewedAge`).
    case skewedAge

    /// How the `User-Agent` of Fabric's requests starts (FabricNet's `URLSessionTransport` sends
    /// `Fabric/<version> (macOS ...)`), the only requests a face changes.
    package static let fabricUserAgentPrefix = "Fabric/"

    /// The shift of `unsigned.age` under `skewedAge`.
    package static let skewedAgeShift = Duration.seconds(70)

    /// The shift of `origin_server_ts` under `skewedAge`.
    package static let skewedTimestampShift = Duration.seconds(-300)

    /// The proxy profiles of the face, in the order they apply; none for `asIs`.
    package var profiles: [ProxyProfile] {
        switch self {
        case .asIs: []
        case .specMinimum: [.specMinimum]
        case .lazyEverywhere: [.lazyEverywhere]
        case .hostile: [.hostile]
        case .skewedAge: [.skewedAge(age: Self.skewedAgeShift, timestamp: Self.skewedTimestampShift, date: nil)]
        }
    }

    /// The event IDs of the malformed items the face splices into every timeline (`ProxyProfile.hostileSplicedEventIDs`):
    /// an oracle comparing Fabric's stored order with the server's leaves out those Fabric keeps as inert items.
    package var splicedEventIDs: Set<String> {
        switch self {
        case .hostile: ProxyProfile.hostileSplicedEventIDs
        case .asIs, .specMinimum, .lazyEverywhere, .skewedAge: []
        }
    }

    /// The name in test results.
    package var description: String {
        rawValue
    }

    /// Sets the face's profiles on `proxy` for Fabric's requests only (`fabricUserAgentPrefix`); `asIs` sets none and
    /// sends nothing, so a listener stays as it opened.
    package func apply(to proxy: FaultProxy) async throws(HarnessFailure) {
        guard !profiles.isEmpty else {
            return
        }
        try await proxy.setProfiles(profiles, for: .userAgentPrefix(Self.fabricUserAgentPrefix))
    }
}
