import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness

/// Acceptance tests of the proxy profiles (ES 1.13.3) on a `CannedUpstream`: each profile rewrites a known upstream
/// answer, so every assertion is an exact value of that answer before and after the profile.
struct ProxyProfileTests {
    /// The room of the canned `/sync` answers.
    private static let room = "!minimal:fabric.test"

    /// A `/sync` answer in tuwunel's shape (every section and count it fills, `unsigned.age` and a `transaction_id`
    /// on its events), which the spec's schema accepts and which carries fields the spec lets a server omit, so the
    /// `spec-minimum` baseline is not vacuous.
    private static let tuwunelShapedSync = #"""
{"next_batch":"s72595_4483_1934","account_data":{"events":[]},"presence":{"events":[]},"to_device":{"events":[]},"device_lists":{"changed":[],"left":[]},"device_one_time_keys_count":{"signed_curve25519":0},"device_unused_fallback_key_types":[],"rooms":{"join":{"!minimal:fabric.test":{"account_data":{"events":[]},"ephemeral":{"events":[]},"state":{"events":[]},"summary":{"m.heroes":[],"m.joined_member_count":1,"m.invited_member_count":0},"unread_notifications":{"highlight_count":0,"notification_count":0},"timeline":{"limited":false,"prev_batch":"p1","events":[
{"type":"m.room.create","state_key":"","sender":"@alice:fabric.test","event_id":"$create","origin_server_ts":1700000000000,"content":{"creator":"@alice:fabric.test","room_version":"10"},"unsigned":{"age":5000}},
{"type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","event_id":"$join","origin_server_ts":1700000000100,"content":{"membership":"join","displayname":"alice"},"unsigned":{"age":4900}},
{"type":"m.room.message","sender":"@alice:fabric.test","event_id":"$kept","origin_server_ts":1700000001000,"content":{"msgtype":"m.text","body":"kept"},"unsigned":{"age":4000,"transaction_id":"txn-kept"}}
]}}},"invite":{},"leave":{},"knock":{}}}
"""#

    /// The route serving `tuwunelShapedSync` for every `/sync`.
    private static let tuwunelShapedSyncRoute = CannedRoute(
        method: .get, path: ProxyFixture.syncPath,
        response: CannedResponse(status: 200, headers: ["Content-Type": "application/json"], body: Array(tuwunelShapedSync.utf8)))

    /// The `spec-minimum` profile removes every optional field a server may omit: the stripped response still
    /// validates against the spec's schema (jsonschema), lacks every field the oracle lists as omissible, and
    /// keeps the room and its message. The baseline has such fields, so the check is not vacuous.
    ///
    /// Weaker oracle: the validity half is independent of the proxy (jsonschema against the spec YAML), but the
    /// omissible list comes from `check_spec.py`, which imports the very `omissible` predicate of
    /// `Tests/Peers/proxy/spec_minimum.py` that the profile prunes with. That half therefore only proves the
    /// profile is consistent with its own predicate; the independent evidence that fields really went missing
    /// is the absent `unsigned.age` read through `SyncInspection` and the smaller body.
    @Test func specMinimumProfileStripsOptionalFields() async throws {
        try await ProxyFixture.with(routes: [Self.tuwunelShapedSyncRoute]) { fixture in
            // Arrange
            let path = ProxyFixture.syncPath
            let baseline = try await fixture.direct.send(ProxyFixture.syncRequest())
            try await fixture.proxy.setProfiles([.specMinimum])

            // Act
            let minimal = try await fixture.viaProxy.send(ProxyFixture.syncRequest())
            let baselineVerdict = try await SpecOracle.verdict(for: baseline, method: .get, path: path)
            let minimalVerdict = try await SpecOracle.verdict(for: minimal, method: .get, path: path)

            // Assert
            guard case .described(let baselineValidity, let baselineOmissible) = baselineVerdict else {
                Issue.record("the spec does not describe \(path): \(baselineVerdict)")
                return
            }
            #expect(baselineValidity == .valid)
            #expect(baselineOmissible.contains("rooms/join/\(Self.room)/timeline/events/2/unsigned/age"))
            #expect(minimalVerdict == .described(.valid, omissibleFields: []))
            let before = try SyncInspection(response: baseline).events(of: Self.room, withBody: "kept")
            let kept = try SyncInspection(response: minimal).events(of: Self.room, withBody: "kept")
            #expect(before == [ObservedEvent(eventID: "$kept", age: 4000, originServerTimestamp: 1_700_000_001_000)])
            #expect(kept == [ObservedEvent(eventID: "$kept", age: nil, originServerTimestamp: 1_700_000_001_000)])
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

    /// Dropping `use_state_after` from the request makes a server answer with `state`, so a client that asked for
    /// `state_after` must cope with its absence: with `spec-minimum` the upstream receives the sync without
    /// `use_state_after` and with its other parameters, and without the profile it receives the parameter as sent.
    @Test func specMinimumProfileDropsUseStateAfterFromSyncRequests() async throws {
        try await ProxyFixture.with(routes: [Self.tuwunelShapedSyncRoute]) { fixture in
            // Arrange
            var request = ProxyFixture.syncRequest()
            request.query["use_state_after"] = "true"
            _ = try await fixture.viaProxy.send(request)
            try await fixture.proxy.setProfiles([.specMinimum])

            // Act
            _ = try await fixture.viaProxy.send(request)

            // Assert
            let received = fixture.upstreamRequests(for: ProxyFixture.syncPath).map(\.query)
            #expect(received == [["use_state_after": "true", "timeout": "0"], ["timeout": "0"]])
        }
    }

    /// `lazy-everywhere` removes the member events of users whose messages are not in the timeline, though the
    /// server sent them, in a `/sync` room and in a `/messages` page alike.
    @Test func lazyEverywhereProfileStripsMembersWithoutTimelineEvents() async throws {
        let alice = "@alice:fabric.test"
        let bob = "@bob:fabric.test"
        let members = [ProxyFixture.member(alice, id: "$alice", timestamp: 1), ProxyFixture.member(bob, id: "$bob", timestamp: 2)]
        let spoken = ProxyFixture.message(id: "$spoken", body: "only alice speaks", sender: alice, timestamp: 3)
        let messagesPath = "/_matrix/client/v3/rooms/\(Self.room)/messages"
        let page: JSONValue = ["chunk": [spoken], "state": .array(members), "start": "t1", "end": "t0"]
        let routes = [
            ProxyFixture.syncRoute(ProxyFixture.syncBody(room: Self.room, state: members, timeline: [spoken])),
            CannedRoute(method: .get, path: messagesPath, response: .json(page)),
        ]
        try await ProxyFixture.with(routes: routes) { fixture in
            // Arrange
            let messages = RawAdminRequest(method: .get, path: messagesPath, query: ["dir": "b"])
            let baseline = try await fixture.direct.send(ProxyFixture.syncRequest())
            let baselinePage = try await fixture.direct.send(messages)
            try await fixture.proxy.setProfiles([.lazyEverywhere])

            // Act
            let lazy = try await fixture.viaProxy.send(ProxyFixture.syncRequest())
            let lazyPage = try await fixture.viaProxy.send(messages)

            // Assert
            #expect(try SyncInspection(response: baseline).memberStateKeys(of: Self.room) == [alice, bob])
            #expect(try SyncInspection(response: lazy).memberStateKeys(of: Self.room) == [alice])
            #expect(try Self.stateKeys(of: baselinePage) == [alice, bob])
            #expect(try Self.stateKeys(of: lazyPage) == [alice])
        }
    }

    /// The state keys of the `state` events of a `/messages` page.
    private static func stateKeys(of page: RawJSONResponse) throws -> [String] {
        try page.document().root.member("state").elements().map { try $0.decode(String.self, at: "state_key") }
    }

    /// `hostile` duplicates every timeline event with its timestamp pushed exactly ten years ahead, appends its six
    /// malformed items, and lists the joined room as an invite too.
    @Test func hostileProfileDuplicatesEventsCrossesSectionsAndSplicesMalformedItems() async throws {
        let timestamp = 1_700_000_000_000
        let timeline = [
            ProxyFixture.message(id: "$one", body: "one", timestamp: timestamp - 2),
            ProxyFixture.message(id: "$two", body: "two", timestamp: timestamp - 1),
            ProxyFixture.message(id: "$poisoned", body: "poisoned", timestamp: timestamp),
        ]
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(ProxyFixture.syncBody(room: Self.room, timeline: timeline))]) { fixture in
            // Arrange
            let tenYears: Int64 = 10 * 365 * 24 * 3600 * 1000
            try await fixture.proxy.setProfiles([.hostile])

            // Act
            let hostile = try await fixture.viaProxy.send(ProxyFixture.syncRequest())

            // Assert
            let inspection = SyncInspection(response: hostile)
            let copies = try inspection.events(of: Self.room, withBody: "poisoned")
            #expect(copies == Array(repeating: ObservedEvent(eventID: "$poisoned", age: nil, originServerTimestamp: Int64(timestamp) + tenYears), count: 2))
            #expect(try inspection.timelineEvents(of: Self.room).count == 2 * timeline.count + 6)
            #expect(try inspection.roomIDs(in: "invite") == [Self.room])
            #expect(try inspection.roomIDs(in: "join") == [Self.room])
        }
    }

    /// The fault-matrix sweep's scope (PLAN W13.1): a `skewed-age` profile scoped to the `Fabric/` user agent shifts
    /// the timestamps a client calling itself Fabric reads, while the same request from another client (nio, the
    /// harness's oracle requests) gets the server's own timestamps through the same proxy.
    @Test func profileScopedToFabricLeavesOtherClientsTheServerAsItIs() async throws {
        let timestamp = 1_700_000_000_000
        let sync = ProxyFixture.syncBody(room: Self.room, timeline: [ProxyFixture.message(id: "$scoped", body: "scoped", timestamp: timestamp)])
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let asFabric = HarnessHTTP(baseURL: fixture.proxy.url, userAgent: "Fabric/0.0 (macOS 27.0.0)")
            try await fixture.proxy.setProfiles(
                [.skewedAge(age: .seconds(0), timestamp: .seconds(-300), date: nil)], for: .userAgentPrefix(ProfileSweep.fabricUserAgentPrefix))

            // Act
            let fabricView = try await asFabric.send(ProxyFixture.syncRequest())
            let otherView = try await fixture.viaProxy.send(ProxyFixture.syncRequest())

            // Assert
            let shifted = try SyncInspection(response: fabricView).events(of: Self.room, withBody: "scoped").map(\.originServerTimestamp)
            let untouched = try SyncInspection(response: otherView).events(of: Self.room, withBody: "scoped").map(\.originServerTimestamp)
            #expect(shifted == [Int64(timestamp) - 300_000])
            #expect(untouched == [Int64(timestamp)])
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
