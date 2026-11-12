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

    /// `olderServer` (CR-W14-15) as the Swift side sends it: with its defaults the listener answers `/versions` with v1.1
    /// alone and no unstable feature and `/capabilities` with only `m.change_password` and `m.room_versions`, the other
    /// capabilities and the body's other members gone; with its own lists it advertises those, and an empty list keeps no
    /// capability; another answer through the same listener (`/sync`) stays byte for byte the upstream's.
    @Test func olderServerProfileAnswersAsAnOlderServer() async throws {
        let capabilitiesPath = "/_matrix/client/v3/capabilities"
        let capabilities: JSONValue = [
            "capabilities": [
                "m.change_password": ["enabled": true], "m.room_versions": ["default": "10", "available": ["10": "stable"]],
                "m.set_displayname": ["enabled": true], "m.get_login_token": ["enabled": true],
            ]
        ]
        let sync = ProxyFixture.syncBody(room: Self.room, timeline: [ProxyFixture.message(id: "$older", body: "older", timestamp: 1_700_000_000_000)])
        let routes = [CannedRoute(method: .get, path: capabilitiesPath, response: .json(capabilities)), ProxyFixture.syncRoute(sync)]
        try await ProxyFixture.with(routes: routes) { fixture in
            // Arrange
            let capabilitiesRequest = RawAdminRequest(method: .get, path: capabilitiesPath)
            let served = try await fixture.direct.send(ProxyFixture.syncRequest())
            try await fixture.proxy.setProfiles([.olderServer()])

            // Act
            let versions = try Self.object(try await fixture.viaProxy.send(ProxyFixture.versions))
            let kept = try Self.object(try await fixture.viaProxy.send(capabilitiesRequest))
            let otherAnswer = try await fixture.viaProxy.send(ProxyFixture.syncRequest())
            try await fixture.proxy.setProfiles([.olderServer(versions: ["r0.6.1", "v1.1"], capabilities: [])])
            let named = try Self.object(try await fixture.viaProxy.send(ProxyFixture.versions))
            let none = try Self.object(try await fixture.viaProxy.send(capabilitiesRequest))

            // Assert
            #expect(versions["versions"] as? [String] == ["v1.1"])
            #expect((versions["unstable_features"] as? [String: Any])?.isEmpty == true)
            #expect(((kept["capabilities"] as? [String: Any]).map { Set($0.keys) }) == ["m.change_password", "m.room_versions"])
            #expect(otherAnswer.body == served.body)
            #expect(named["versions"] as? [String] == ["r0.6.1", "v1.1"])
            #expect((none["capabilities"] as? [String: Any])?.isEmpty == true)
        }
    }

    /// The JSON object `response` carries.
    private static func object(_ response: RawJSONResponse) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }

    /// The scope of a server-quirk case (`ServerFace`): a `skewed-age` profile scoped to the `Fabric/` user agent shifts
    /// the timestamps a client calling itself Fabric reads, while the same request from another client (nio, the
    /// harness's oracle requests) gets the server's own timestamps through the same proxy.
    @Test func profileScopedToFabricLeavesOtherClientsTheServerAsItIs() async throws {
        let timestamp = 1_700_000_000_000
        let sync = ProxyFixture.syncBody(room: Self.room, timeline: [ProxyFixture.message(id: "$scoped", body: "scoped", timestamp: timestamp)])
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let asFabric = HarnessHTTP(baseURL: fixture.proxy.url, userAgent: "Fabric/0.0 (macOS 27.0.0)")
            try await fixture.proxy.setProfiles(
                [.skewedAge(age: .seconds(0), timestamp: .seconds(-300), date: nil)], for: .userAgentPrefix(ServerFace.fabricUserAgentPrefix))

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

    /// Each face, applied as a server-quirk fixture applies it, rewrites the answers a client calling itself Fabric
    /// reads exactly as its profile says, and leaves another client's answer through the same listener byte for byte
    /// the server's: `asIs` changes nothing, `specMinimum` drops the optional `unsigned.age`, `lazyEverywhere` drops the
    /// member event of the user who sent nothing, `hostile` doubles the event with its timestamp ten years ahead, and
    /// `skewedAge` adds PN-S17's 70 s to the age and moves the timestamp 300 s back.
    @Test(arguments: ServerFace.allCases)
    func serverFaceRewritesOnlyWhatFabricReads(face: ServerFace) async throws {
        let timestamp: Int64 = 1_700_000_000_000
        let alice = "@alice:fabric.test"
        let bob = "@bob:fabric.test"
        let sync = ProxyFixture.syncBody(
            room: Self.room, state: [ProxyFixture.member(alice, id: "$alice", timestamp: 1), ProxyFixture.member(bob, id: "$bob", timestamp: 2)],
            timeline: [ProxyFixture.message(id: "$faced", body: "faced", sender: alice, timestamp: Int(timestamp), age: 4_000)])
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let asFabric = HarnessHTTP(baseURL: fixture.proxy.url, userAgent: "Fabric/0.0 (macOS 27.0.0)")
            let served = try await fixture.direct.send(ProxyFixture.syncRequest())
            try await face.apply(to: fixture.proxy)

            // Act
            let fabricView = try await asFabric.send(ProxyFixture.syncRequest())
            let otherView = try await fixture.viaProxy.send(ProxyFixture.syncRequest())

            // Assert
            let fabric = SyncInspection(response: fabricView)
            let events = try fabric.events(of: Self.room, withBody: "faced")
            let members = try fabric.memberStateKeys(of: Self.room)
            let tenYears: Int64 = 10 * 365 * 24 * 3600 * 1000
            let original = ObservedEvent(eventID: "$faced", age: 4_000, originServerTimestamp: timestamp)
            switch face {
            case .asIs:
                #expect(fabricView.body == served.body)
            case .specMinimum:
                #expect(events == [ObservedEvent(eventID: "$faced", age: nil, originServerTimestamp: timestamp)])
                #expect(members == [alice, bob])
            case .lazyEverywhere:
                #expect(events == [original])
                #expect(members == [alice])
            case .hostile:
                #expect(events == Array(repeating: ObservedEvent(eventID: "$faced", age: 4_000, originServerTimestamp: timestamp + tenYears), count: 2))
            case .skewedAge:
                #expect(events == [ObservedEvent(eventID: "$faced", age: 74_000, originServerTimestamp: timestamp - 300_000)])
                #expect(members == [alice, bob])
            }
            #expect(otherView.body == served.body)
        }
    }

    /// `skewedAge` on a listener that answers server time from its virtual clock: after 90 virtual seconds Fabric reads
    /// an age of exactly 90 s plus PN-S17's 70 s and a timestamp 300 s earlier, another client reads the clock's 90 s
    /// and the server's timestamp, and both read the same `Date`, which the face leaves as the homeserver's own.
    @Test func skewedAgeFaceShiftsAgeAndOriginOnTheVirtualClock() async throws {
        let timestamp: Int64 = 1_700_000_000_000
        let sync = ProxyFixture.syncBody(
            room: Self.room, timeline: [ProxyFixture.message(id: "$aged", body: "aged", timestamp: Int(timestamp), age: 1_000)])
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let asFabric = HarnessHTTP(baseURL: fixture.proxy.url, userAgent: "Fabric/0.0 (macOS 27.0.0)")
            try await fixture.proxy.setServerTime(age: .fromVirtualClock, date: .fromVirtualClock)
            try await ServerFace.skewedAge.apply(to: fixture.proxy)
            try await fixture.proxy.advanceClock(by: .seconds(90))

            // Act
            let fabricView = try await asFabric.send(ProxyFixture.syncRequest())
            let otherView = try await fixture.viaProxy.send(ProxyFixture.syncRequest())

            // Assert
            let fabricEvents = try SyncInspection(response: fabricView).events(of: Self.room, withBody: "aged")
            let otherEvents = try SyncInspection(response: otherView).events(of: Self.room, withBody: "aged")
            #expect(fabricEvents == [ObservedEvent(eventID: "$aged", age: 160_000, originServerTimestamp: timestamp - 300_000)])
            #expect(otherEvents == [ObservedEvent(eventID: "$aged", age: 90_000, originServerTimestamp: timestamp)])
            #expect(fabricView.headers["date"] != nil)
            #expect(fabricView.headers["date"] == otherView.headers["date"])
        }
    }
}
