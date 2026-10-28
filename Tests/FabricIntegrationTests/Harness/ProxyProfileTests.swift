import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness

/// Acceptance tests of the proxy profiles.
struct ProxyProfileTests {
    /// With a profile of +70 s age, -300 s timestamp and +70 s on the `Date` header, the same event reads 70
    /// seconds older, was sent 300 seconds earlier, and the response claims to come from 70 seconds ahead.
    @Test func skewedAgeProfileShiftsAgeAndOriginTimestamp() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "skew")
            try await fixture.send("skewed", to: room)
            let baseline = try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            try await fixture.proxy.setProfiles([.skewedAge(age: .seconds(70), timestamp: .seconds(-300), date: .seconds(70))])

            // Act
            let skewed = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            let original = try #require(try SyncInspection(response: baseline).events(of: room, withBody: "skewed").first)
            let shifted = try #require(try SyncInspection(response: skewed).events(of: room, withBody: "skewed").first)
            let originalAge = try #require(original.age)
            let shiftedAge = try #require(shifted.age)
            #expect(shifted.eventID == original.eventID)
            #expect((70_000..<75_000).contains(shiftedAge - originalAge), "age moved by \(shiftedAge - originalAge) ms")
            #expect(shifted.originServerTimestamp == original.originServerTimestamp - 300_000)
            let dateBefore = try Date(try #require(baseline.headers["date"]), strategy: .http)
            let dateAfter = try Date(try #require(skewed.headers["date"]), strategy: .http)
            let dateShift = dateAfter.timeIntervalSince(dateBefore)
            #expect((68.0..<75.0).contains(dateShift), "date moved by \(dateShift) s")
        }
    }

    /// The `spec-minimum` profile removes every optional field a server may omit: the stripped response still
    /// validates against the spec's schema (jsonschema), lacks every field the oracle lists as omissible, and
    /// keeps the room and its message. The baseline from tuwunel has such fields, so the check is not vacuous.
    ///
    /// Weaker oracle: the validity half is independent of the proxy (jsonschema against the spec YAML), but the
    /// omissible list comes from `check_spec.py`, which imports the very `omissible` predicate of
    /// `Tests/Peers/proxy/spec_minimum.py` that the profile prunes with. That half therefore only proves the
    /// profile is consistent with its own predicate; the independent evidence that fields really went missing
    /// is the absent `unsigned.age` read through `SyncInspection` and the smaller body.
    @Test func specMinimumProfileStripsOptionalFields() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let path = "/_matrix/client/v3/sync"
            let room = try await fixture.createRoom(name: "minimal")
            try await fixture.send("kept", to: room)
            let baseline = try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            try await fixture.proxy.setProfiles([.specMinimum])

            // Act
            let minimal = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            let baselineVerdict = try await SpecOracle.verdict(for: baseline, method: .get, path: path)
            let minimalVerdict = try await SpecOracle.verdict(for: minimal, method: .get, path: path)

            // Assert
            guard case .described(let baselineValidity, let baselineOmissible) = baselineVerdict else {
                Issue.record("the spec does not describe \(path): \(baselineVerdict)")
                return
            }
            #expect(baselineValidity == .valid)
            #expect(baselineOmissible.isEmpty == false)
            #expect(minimalVerdict == .described(.valid, omissibleFields: []))
            let kept = try SyncInspection(response: minimal).events(of: room, withBody: "kept")
            #expect(kept.count == 1)
            #expect(kept.first?.age == nil)
            #expect(minimal.body.count < baseline.body.count)
        }
    }

    /// The age a sweep hands Fabric, which age-classifying oracles read (`ProfileSweep.age`): `spec-minimum` sends none
    /// (the profile strips `unsigned.age`, above), `skewed-age` shifts it by the sweep's own shift, and the other
    /// profiles and a run without a sweep leave it alone.
    @Test func sweptAgeFollowsTheSweepProfile() {
        // Arrange
        let sweeps: [ProfileSweep] = [.off, .on(.specMinimum), .on(.skewedAge(age: .seconds(70), timestamp: .seconds(-300), date: nil)), .on(.hostile), .on(.lazyEverywhere)]

        // Act
        let ages = sweeps.map(\.age)

        // Assert
        #expect(ages == [.unchanged, .omitted, .shifted(.seconds(70)), .unchanged, .unchanged])
    }

    /// The oracle itself is not vacuous: a sync response without its required `next_batch` is invalid.
    @Test func specOracleRejectsASyncResponseMissingItsRequiredField() async throws {
        // Arrange
        let response = RawJSONResponse(status: 200, headers: [:], body: Data(#"{"rooms":{}}"#.utf8))

        // Act
        let verdict = try await SpecOracle.verdict(for: response, method: .get, path: "/_matrix/client/v3/sync")

        // Assert
        guard case .described(.invalid(let errors), _) = verdict else {
            Issue.record("expected a described, invalid verdict, got \(verdict)")
            return
        }
        #expect(errors.contains { $0.contains("next_batch") })
    }

    /// Dropping `use_state_after` from the request makes the server answer with `state`, so a client that asked
    /// for `state_after` must cope with its absence.
    @Test func specMinimumProfileDropsUseStateAfterFromSyncRequests() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "state after")
            var request = fixture.syncRequest()
            request.query["use_state_after"] = "true"
            let asked = try await fixture.direct.send(request, bearer: fixture.alice.accessToken)
            try await fixture.proxy.setProfiles([.specMinimum])

            // Act
            let answered = try await fixture.viaProxy.send(request, bearer: fixture.alice.accessToken)

            // Assert
            let askedRoom = try asked.document().root.member("rooms").member("join").member(JSONKey(room))
            let answeredRoom = try answered.document().root.member("rooms").member("join").member(JSONKey(room))
            #expect(askedRoom["state_after"] != nil)
            #expect(answeredRoom["state_after"] == nil)
        }
    }

    /// `lazy-everywhere` removes the member events of users whose messages are not in the timeline, though the
    /// server sent them.
    @Test func lazyEverywhereProfileStripsMembersWithoutTimelineEvents() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let bob = try await fixture.instance.registerUser(prefix: "bob")
            let room = try await fixture.createRoom(name: "lazy")
            _ = try await fixture.direct.send(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/rooms/\(room)/invite", body: ["user_id": .string(bob.userID.rawValue)]),
                bearer: fixture.alice.accessToken
            ).requiring(status: 200..<300, path: "invite")
            _ = try await fixture.direct.send(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room)", body: [:]), bearer: bob.accessToken
            ).requiring(status: 200..<300, path: "join")
            try await fixture.send("only alice speaks", to: room)
            var request = fixture.syncRequest()
            request.query["filter"] = #"{"room":{"timeline":{"limit":1}}}"#
            let baseline = try await fixture.direct.send(request, bearer: fixture.alice.accessToken)
            try await fixture.proxy.setProfiles([.lazyEverywhere])

            // Act
            let lazy = try await fixture.viaProxy.send(request, bearer: fixture.alice.accessToken)

            // Assert
            let before = try SyncInspection(response: baseline).memberStateKeys(of: room).sorted()
            let after = try SyncInspection(response: lazy).memberStateKeys(of: room)
            #expect(before == [bob.userID.rawValue, fixture.alice.userID.rawValue].sorted())
            #expect(after == [fixture.alice.userID.rawValue])
        }
    }

    /// `hostile` duplicates events, lists the joined room as an invite too, pushes timestamps ten years ahead
    /// and splices malformed items into the timeline.
    @Test func hostileProfileDuplicatesEventsCrossesSectionsAndSplicesMalformedItems() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "hostile")
            try await fixture.send("poisoned", to: room)
            let baseline = try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            try await fixture.proxy.setProfiles([.hostile])

            // Act
            let hostile = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            let original = try #require(try SyncInspection(response: baseline).events(of: room, withBody: "poisoned").first)
            let copies = try SyncInspection(response: hostile).events(of: room, withBody: "poisoned")
            let baselineCount = try SyncInspection(response: baseline).timelineEvents(of: room).count
            let hostileCount = try SyncInspection(response: hostile).timelineEvents(of: room).count
            #expect(copies.count == 2)
            #expect(copies.allSatisfy { $0.eventID == original.eventID })
            #expect(copies.allSatisfy { $0.originServerTimestamp > original.originServerTimestamp + 9 * 365 * 24 * 3600 * 1000 })
            #expect(hostileCount == baselineCount * 2 + 6)
            let invites = try SyncInspection(response: hostile).roomIDs(in: "invite")
            #expect(invites.contains(room))
            #expect(Set(invites) == Set(try SyncInspection(response: hostile).roomIDs(in: "join")))
            let joins = try SyncInspection(response: hostile).roomIDs(in: "join")
            #expect(joins.contains(room))
        }
    }

    /// The fault-matrix sweep's scope (PLAN W13.1): a `skewed-age` profile scoped to the `Fabric/` user agent shifts
    /// the timestamps a client calling itself Fabric reads, while the same request from another client (nio, the
    /// harness's oracle requests) gets tuwunel's own timestamps through the same proxy.
    @Test(
        .disabled(
            if: HarnessEnvironment.current.profileSweep != .off,
            "it presents itself as Fabric to the proxies, so a sweep's own profile would change its view as well"))
    func profileScopedToFabricLeavesOtherClientsTheServerAsItIs() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "scoped")
            try await fixture.send("scoped", to: room)
            let asFabric = HarnessHTTP(baseURL: fixture.proxy.url, userAgent: "Fabric/0.0 (macOS 27.0.0)")
            try await fixture.proxy.setProfiles(
                [.skewedAge(age: .seconds(0), timestamp: .seconds(-300), date: nil)], for: .userAgentPrefix(ProfileSweep.fabricUserAgentPrefix))

            // Act
            let fabricView = try await asFabric.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            let otherView = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)

            // Assert
            let original = try #require(
                try SyncInspection(response: try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken))
                    .events(of: room, withBody: "scoped").first)
            let shifted = try #require(try SyncInspection(response: fabricView).events(of: room, withBody: "scoped").first)
            let untouched = try #require(try SyncInspection(response: otherView).events(of: room, withBody: "scoped").first)
            #expect(shifted.originServerTimestamp == original.originServerTimestamp - 300_000)
            #expect(untouched.originServerTimestamp == original.originServerTimestamp)
        }
    }

    /// `FABRIC_PROXY_PROFILE` picks the sweep's profile: the four profile names map to their profiles (`skewed-age`
    /// with PN-S17's +70 s age and -300 s timestamps), absence or an empty value is no sweep, and any other value is
    /// refused rather than read as no sweep.
    @Test func sweepVariableNamesTheFourProfilesAndRefusesAnythingElse() {
        // Arrange
        let values: [String?] = [nil, "", "spec-minimum", "lazy-everywhere", "hostile", "skewed-age", "Hostile"]

        // Act
        let sweeps = values.map { value in
            HarnessEnvironment(variables: value.map { ["FABRIC_PROXY_PROFILE": $0] } ?? [:]).profileSweep
        }

        // Assert
        #expect(
            sweeps == [
                .off, .off, .on(.specMinimum), .on(.lazyEverywhere), .on(.hostile),
                .on(.skewedAge(age: .seconds(70), timestamp: .seconds(-300), date: nil)), .refused("Hostile"),
            ])
    }
}
