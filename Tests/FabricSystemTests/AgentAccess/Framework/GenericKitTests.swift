import FabricAccount
import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The generic kit itself (agent access 17.3 to 17.6): the generated index holds every scenario file's cases, every
/// served tool has one, every case binds to the world, each role binds to the world's own room, person, device, event,
/// name or file, every leaf has a rule and a leaf without one stops the case, each effect probe reads exactly what a
/// person sees, nio's to-device sends arrive as sent, each gate witness flips its fact, each event trigger produces its
/// kind, a command case runs under either owner, and a step whose command the server refuses fails at once. So a broken
/// kit piece fails here, not silently in the generic tests.
@Suite(.scratchDirectory, .serialized)
struct GenericKitTests {
    /// Every provider of the generated index contributes its cases, its `toolCase` first and `fixture_moderate` one per
    /// moderation value, each provider one tool, so the generic tests run each registered case.
    @Test func indexYieldsEveryRegisteredCase() {
        // Arrange
        let providers = ToolCaseIndex.providers

        // Act
        let cases = GenericCases.all

        // Assert
        #expect(providers.allSatisfy { provider in provider.toolCases.first?.tool == provider.toolCase.tool })
        #expect(cases.filter { $0.tool == "fixture_moderate" }.count == 4)
        #expect(Set(cases.map(\.tool)).count == providers.count)
    }

    /// Every tool the fixture host serves, production's and the fixtures', has a registered case, and every case names a
    /// served tool, so a fixture added without its scenario file (or a scenario file for a tool nobody serves) fails here
    /// before the generic tests silently skip it; lint L31 checks only production's tools.
    @Test func everyServedToolHasACase() throws {
        // Arrange
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)

        // Act
        let cased = Set(GenericCases.all.map(\.tool))

        // Assert
        #expect(cased == Set(catalog.descriptors.map(\.name.rawValue)))
    }

    /// A case whose probe watches a state type the call never sets (the fixture state's call, probed for another type)
    /// is reported as an effect not seen once, so a broken probe cannot pass the generic tests.
    @Test func caseWithABrokenEffectProbeIsReported() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let broken = ToolCase(
                "fixture_room_gated", arguments: ["conversation": .room(.scratch), "gate": .literal("send_state")],
                effect: .stateEvent("app.fabric.fixture.other", in: .scratch))

            // Act
            let findings = try await kit.annotationFindings(of: broken, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [.effectNotSeenOnce(0)])
        }
    }

    /// Each identifier leaf's grammar has its rule (a room ID or a conversation is the plain room, a user bob, an event
    /// the plain room's latest, a device a fresh one of alice's, an alias the public room's, an MXC URI one naming no
    /// media, a handle and a cursor well-formed ones nobody was given), text a fresh name and a file input the corpus
    /// JPEG; a leaf of another shape stops the case with the tool and member named, never a guessed value.
    @Test func everyLeafHasItsRuleAndALeafWithoutOneStopsTheCase() throws {
        // Arrange
        let leaves: [(JSONValue, SynthesisRule?)] = [
            (["type": "string", "format": "matrix-room-id", "pattern": "^![^:]+(:.+)?$"], .role(.room(.plain))),
            (["type": "string", "format": "matrix-room-id-or-alias"], .role(.room(.plain))),
            (["type": "string", "format": "matrix-user-id"], .role(.person(.bob))),
            (["type": "string", "format": "matrix-event-id"], .role(.event(.latestIn(.plain)))),
            (["type": "string", "format": "matrix-device-id"], .role(.ownDevice(.fresh))),
            (["type": "string", "format": "matrix-room-alias"], .publicAlias),
            (["type": "string", "format": "matrix-server-name"], .serverName),
            (["type": "string", "pattern": "^mxc://.+$"], .mediaURI),
            (["type": "string", "pattern": "^op_[A-Za-z0-9_-]{22}$"], .literal(.string("op_" + String(repeating: "A", count: 22)))),
            (["type": "string", "pattern": "^[A-Za-z0-9_.-]{1,64}$"], .requestID),
            (["type": "string", "description": "An opaque cursor Fabric gave this client."], .literal("kit-unknown-cursor")),
            (["type": "string", "maxLength": 100], .role(.freshName)),
            (["type": "object", "properties": ["path": ["type": "string"], "base64": ["type": "string"]]], .role(.file(.jpeg))),
            (["type": "string", "enum": ["kick", "ban"]], .literal("kick")),
            (["type": "integer", "minimum": 2], .literal(2)),
            (["type": "boolean"], .literal(false)),
            (["type": "object", "properties": ["x": ["type": "string"]]], nil),
            (["type": "string", "pattern": "^[a-z][a-z0-9_]*$"], nil),
            (["type": "array"], nil),
        ]

        // Act
        let rules = try leaves.map { leaf in ArgumentSynthesis.rule(for: try Self.view(leaf.0)) }
        let tool = ListedTool(name: "kit_tool", readOnly: true, idempotent: nil, properties: ["shape": try Self.view(["type": "object"])], required: ["shape"])
        let failure = #expect(throws: CaseRunFailure.self) {
            _ = try ArgumentSynthesis.rule(for: "shape", of: tool)
        }

        // Assert
        #expect(rules == leaves.map(\.1))
        #expect(failure == .noSynthesisRule(tool: "kit_tool", member: "shape"))
    }

    /// Each role binds to the world's own value: `.room(.plain)` the plain room, `.room(.scratch)` the first scratch room,
    /// `.room(.encrypted)` an encrypted room alice joined with bob, the people bob and carol, `.ownDevice(.fresh)` a new
    /// device of alice's that is not her Fabric device and never comes again, `.event(.latestIn(.plain))` the plain room's
    /// newest event, `.freshName` a name no earlier bind gave and `.file(.jpeg)` the corpus JPEG with its GPS position.
    @Test func eachRoleBindsToTheWorldsOwnValue() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let roles: [String: ToolArgument] = [
                "plain": .room(.plain), "scratch": .room(.scratch), "encrypted": .room(.encrypted), "bob": .person(.bob), "carol": .person(.carol),
                "device": .ownDevice(.fresh), "event": .event(.latestIn(.plain)), "name": .freshName, "file": .file(.jpeg),
            ]
            let tool = ListedTool(name: "kit_roles", readOnly: true, idempotent: nil, properties: [:], required: [])
            let latest = try await kit.rig.post(kit.rig.tenant.name("Latest"), to: kit.world.plainRoom, as: kit.world.bob, transaction: "kit-latest")
            try await kit.settle()

            // Act
            let first = try await kit.bind(ToolCase("kit_roles", arguments: roles), for: tool)
            let second = try await kit.bind(ToolCase("kit_roles", arguments: ["device": .ownDevice(.fresh), "name": .freshName]), for: tool)

            // Assert
            let bound = first.arguments
            let encrypted = try await kit.worldPart { try await $0.room(.encryptedRoom) }
            #expect(bound["plain"] == .string(kit.world.plainRoom.rawValue))
            #expect(bound["scratch"] == .string(kit.world.scratchRooms[0].rawValue))
            #expect(bound["encrypted"] == .string(encrypted.rawValue))
            #expect(try await kit.roomEvents(in: encrypted).contains { $0.type == "m.room.encryption" && $0.isState })
            #expect(try await kit.joinedMembers(of: encrypted) == [kit.world.alice.user.userID.rawValue, kit.world.bob.userID.rawValue].sorted())
            #expect(bound["bob"] == .string(kit.world.bob.userID.rawValue))
            #expect(bound["carol"] == .string(kit.world.carol.userID.rawValue))
            let devices = try await kit.aliceDevices()
            #expect(bound["device"] != .string(kit.world.alice.user.deviceID.rawValue))
            #expect(bound["device"].flatMap(Self.text).map(devices.contains) == true)
            #expect(second.arguments["device"] != bound["device"])
            #expect(second.arguments["device"].flatMap(Self.text).map(devices.contains) != false)
            #expect(bound["event"] == .string(latest.rawValue))
            #expect(bound["name"] != second.arguments["name"])
            let path = try #require(bound["file"].flatMap { try? Self.view($0).decode(String.self, at: "path") })
            #expect(KitFileCorpus.hasLocation(try Data(contentsOf: URL(filePath: path))))
            #expect(first.rooms.byRole == [.plain: kit.world.plainRoom, .scratch: kit.world.scratchRooms[0], .encrypted: encrypted])
        }
    }

    /// Every part of the world, asked for before the owner first syncs, is at the server as recorded: the encrypted
    /// room and the encrypted direct chat with bob (alice's `m.direct` naming the chat), bob's 30 seeded messages in the
    /// plain and the encrypted room (the mention, reply, thread reply, edit, reaction, image and long message among
    /// them, nio decrypting every message of the encrypted room's), the pending invitation, the public room under its alias and in the
    /// directory with the directory entries, the knock-only room alice is not in, the room alice left and the room she
    /// muted.
    @Test func everyWorldPartIsAtTheServerAsRecorded() async throws {
        try await MCPScenario.with(world: Set(WorldPart.allCases)) { kit in
            // Arrange
            let alice = kit.world.alice.user
            let parts = kit.parts

            // Act
            let encrypted = try await parts.room(.encryptedRoom)
            let direct = try await parts.room(.encryptedDirectChat)
            let alias = try await parts.publicAlias()
            let directory = try await kit.publicRoomIDs()
            let aliased = try await kit.roomID(ofAlias: alias)
            let bob = try await kit.nio(.bob)
            let decrypted = try await bob.roomEvents(in: encrypted).filter { $0.type == "m.room.message" && $0.decrypted }.count

            // Assert
            #expect(try await kit.roomEvents(in: encrypted).contains { $0.type == "m.room.encryption" && $0.isState })
            #expect(try await kit.roomEvents(in: direct).contains { $0.type == "m.room.encryption" && $0.isState })
            #expect(try await kit.directChats() == [kit.world.bob.userID.rawValue: [direct.rawValue]])
            for room in [kit.world.plainRoom, encrypted] {
                let seeded = await parts.seededMessages(in: room)
                #expect(seeded.count == 30)
                #expect(Set(seeded.map(\.kind)) == [.text, .mention, .reply, .threadReply, .edit, .reaction, .image, .long])
                #expect(try await kit.latestEvent(in: room) == seeded.last?.eventID)
            }
            #expect(decrypted == 29)
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.pendingInvitation)) == "invite")
            #expect(aliased == (try await parts.room(.publicRoom)))
            #expect(directory.isSuperset(of: [try await parts.room(.publicRoom)] + (try await parts.directoryEntries()).map(\.room)))
            #expect(try await kit.joinRule(of: parts.room(.knockOnlyRoom)) == "knock")
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.knockOnlyRoom)) == nil)
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.leftRoom)) == "leave")
            #expect(try await kit.roomPushRuleActions(parts.room(.mutedRoom)) == [])
        }
    }

    /// Every registered case binds to the world with no `CaseRunFailure`, and so does every served tool with nothing
    /// registered, its required members all synthesised: a room or a user ID no case registers is the world's, never
    /// `noSynthesisRule`. The scratch pool grows when cases take more rooms than it holds.
    @Test func everyCaseAndEveryUnregisteredToolBinds() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let listing = try await client.listing()
            let cases = GenericCases.all + Set(GenericCases.all.map(\.tool)).sorted().map { ToolCase($0) }

            // Act
            var failures: [String] = []
            for toolCase in cases {
                do {
                    _ = try await kit.bind(toolCase, for: try ListedTool.named(toolCase.tool, in: listing), runningSetup: false)
                } catch {
                    failures.append("\(toolCase.testDescription): \(error)")
                }
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(failures == [])
        }
    }

    /// `.media(in:)` counts exactly the attachment events whose bytes nio's bob downloads at the size the event states:
    /// one more after bob posts the corpus JPEG, none more after a text or an attachment that states a size its bytes do
    /// not have; `.toDevice(type)` counts exactly the to-device messages of its type at bob's nio device: one more after
    /// a fresh device of alice's sends one, none more after another type.
    @Test func mediaAndToDeviceProbesCountExactlyTheirEffect() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let rooms = BoundRooms(byRole: [.plain: kit.world.plainRoom])
            let bob = try await kit.nio(.bob)
            let device = try await kit.freshDevice()
            let mediaBefore = try await kit.reading(of: .media(in: .plain), rooms: rooms)
            let pingsBefore = try await kit.reading(of: .toDevice("app.fabric.fixture.ping"), rooms: rooms)

            // Act
            try await kit.postAttachment(in: kit.world.plainRoom, statingExtraBytes: 0)
            let afterPhoto = try await kit.reading(of: .media(in: .plain), rooms: rooms)
            _ = try await bob.sendText("not an attachment", to: kit.world.plainRoom)
            try await kit.postAttachment(in: kit.world.plainRoom, statingExtraBytes: 1)
            let afterOthers = try await kit.reading(of: .media(in: .plain), rooms: rooms)
            try await device.peer.sendToDevice("app.fabric.fixture.ping", content: ["n": 1], to: kit.world.bob.userID, device: kit.world.bob.deviceID, as: .plaintext)
            let afterPing = try await kit.reading(of: .toDevice("app.fabric.fixture.ping"), rooms: rooms)
            try await device.peer.sendToDevice("app.fabric.fixture.other", content: ["n": 2], to: kit.world.bob.userID, device: kit.world.bob.deviceID, as: .plaintext)
            let afterOther = try await kit.reading(of: .toDevice("app.fabric.fixture.ping"), rooms: rooms)

            // Assert
            #expect(mediaBefore == 0)
            #expect(afterPhoto == 1)
            #expect(afterOthers == 1)
            #expect(pingsBefore == 0)
            #expect(afterPing == 1)
            #expect(afterOther == 1)
        }
    }

    /// nio's to-device sends, as a given device of a given user, arrive at the other peer's device as sent: the
    /// plaintext one as its own type, not encrypted and naming no device; the Olm one as the same type, decrypted by
    /// nio, naming the sending device; both with the content sent and from the sending user.
    @Test func toDeviceSendsArriveInPlaintextAndOlmEncrypted() async throws {
        let tenant = try await ServerFarm.shared.tenant(.standard)
        let sender = try await tenant.registerUser(prefix: "alice")
        let receiver = try await tenant.registerUser(prefix: "bob")
        let from = try await NioPeer.start(account: sender, homeserver: tenant.serverURL)
        let to = try await NioPeer.start(account: receiver, homeserver: tenant.serverURL)
        do {
            // Arrange
            try await from.syncOnce()
            try await to.syncOnce()

            // Act
            try await from.sendToDevice("app.fabric.fixture.ping", content: ["n": 1], to: receiver.userID, device: receiver.deviceID, as: .plaintext)
            try await from.sendToDevice("app.fabric.fixture.ping", content: ["n": 2], to: receiver.userID, device: receiver.deviceID, as: .olm)
            try await to.syncOnce()
            let received = to.toDeviceReceived.filter { $0.type == "app.fabric.fixture.ping" }

            // Assert
            #expect(
                received == [
                    ReceivedToDevice(type: "app.fabric.fixture.ping", sender: sender.userID.rawValue, senderDevice: nil, encrypted: false, content: #"{"n":1}"#),
                    ReceivedToDevice(
                        type: "app.fabric.fixture.ping", sender: sender.userID.rawValue, senderDevice: sender.deviceID.rawValue, encrypted: true,
                        content: #"{"n":2}"#),
                ])
        } catch {
            await from.stop()
            await to.stop()
            throw error
        }
        await from.stop()
        await to.stop()
    }

    /// Every gate case the served catalog declares has a witness, every `AccountAction` a classification that agrees
    /// with 17.6's named cases; and each room witness flips its fact as `fixture_room_gated` reads it: a power, send or
    /// state level above alice's refuses the gate with the fact of its own key, at her level the gate holds, and alice
    /// invited holds the membership gate while alice joined refuses it.
    @Test func gateWitnessesFlipTheirFacts() async throws {
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
        let declared = Set(catalog.descriptors.flatMap { Self.witnesses(of: $0) })
        #expect(declared.isSuperset(of: [.power("invite"), .power("kick"), .power("ban"), .power("redact"), .invitedMembership]))
        #expect([AccountAction.sendText, .joinRoom, .browseDirectory, .markRead, .acceptInvite, .declineInvite, .leave].allSatisfy {
            AccountActionWitness.of($0) == .universal
        })
        #expect([AccountAction.searchUsers, .startDirectChat, .searchDirectory, .setDisplayName].allSatisfy {
            AccountActionWitness.of($0) != .universal
        })
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try await kit.witnessRoom()
            let invitedRoom = try await kit.witnessRoom(joined: false)
            let levels: [(GateWitness, String, String)] = [
                (.power("invite"), "power_invite", "power:invite"), (.power("kick"), "power_kick", "power:kick"), (.power("ban"), "power_ban", "power:ban"),
                (.power("redact"), "power_redact", "power:redact"), (.sendEvent("m.room.message"), "send_event", "power:"),
            ]

            // Act
            var readings: [String] = []
            for (witness, gate, fact) in levels {
                for holds in [false, true] {
                    try await kit.make(witness, holds: holds, in: room)
                    let refusal = try await kit.roomGateRefusal(gate, in: room, through: client)
                    readings.append("\(witness) \(holds): \(refusal.map { $0.fact?.hasPrefix(fact) == true ? "refused by its fact" : "\($0)" } ?? "holds")")
                }
            }
            let whileInvited = try await kit.roomGateRefusal("membership", in: invitedRoom, through: client)
            try await kit.make(.invitedMembership, holds: false, in: invitedRoom)
            let onceJoined = try await kit.roomGateRefusal("membership", in: invitedRoom, through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(readings == levels.flatMap { ["\($0.0) false: refused by its fact", "\($0.0) true: holds"] })
            #expect(whileInvited == nil)
            #expect(onceJoined != nil)
        }
    }

    /// Each event trigger, fired once, makes a `wait_for_events` after the cursor before it return its kind.
    @Test func eventTriggersProduceTheirKinds() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.read)
            var cursor = try await kit.eventCursor(through: client)

            // Act
            var produced: [String: [String]] = [:]
            for trigger in EventTrigger.allCases {
                try await kit.fire(trigger)
                let read = try await kit.eventKinds(after: cursor, through: client)
                produced[trigger.kind] = read.kinds
                cursor = read.cursor
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            for trigger in EventTrigger.allCases {
                #expect(produced[trigger.kind]?.contains(trigger.kind) == true, "\(trigger) produced \(produced[trigger.kind] ?? [])")
            }
        }
    }

    /// A command case runs through the generic oracle with the agent owning alice's account and no app running: its step
    /// is allowed through an app host launched for the answer, the command acts once as its probe sees, and the agent
    /// owns the account again after.
    @Test func commandCaseRunsUnderTheAgentOwner() async throws {
        try await MCPScenario.with(owner: .agent, catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let findings = try await kit.annotationFindings(of: FixtureStepToolTests.toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [])
            #expect(kit.owner == .agent)
        }
    }

    /// When the server refuses the command an allowed step sends, the generic oracle fails at once naming what the
    /// listeners logged, instead of waiting for news that cannot come until the MCP peer's read timeout.
    @Test func allowedStepWhoseCommandTheServerRefusesFailsAtOnce() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            try await kit.refuseSends()

            // Act
            let failure = await #expect(throws: MCPScenarioFailure.self) {
                _ = try await kit.annotationFindings(of: FixtureStepToolTests.toolCase, client: client)
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            guard case .noAcceptedRequest(let logged) = failure else {
                Issue.record("expected noAcceptedRequest, got \(String(describing: failure))")
                return
            }
            #expect(logged.contains { $0.hasPrefix("PUT /_matrix/client/v3/rooms/") && $0.contains("/send/") })
        }
    }

    /// A client connected with a profile declares the profile's client: its request row records the profile's
    /// `clientInfo` name as the name the client calls itself, for each of two profiles.
    @Test func clientProfilesDeclareTheirClients() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let profiles: [ClientProfile] = [.claudeCode, .minimal]

            // Act
            var names: [String] = []
            for profile in profiles {
                let client = try await kit.client(.read, profile: profile)
                names.append(contentsOf: try await kit.requestNames())
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(Set(names).isSuperset(of: profiles.map(\.declaration.name)))
        }
    }

    /// The witness of every gate case `descriptor` declares (agent access 17.6), read from its descriptors only.
    private static func witnesses(of descriptor: AccessToolDescriptor) -> [GateWitness] {
        let rooms = descriptor.roomGates.map { room -> GateWitness in
            switch room.gate {
            case .membership: .invitedMembership
            case .pendingInvite: .pendingInvite
            case .sendEvent(let type): .sendEvent(type.rawValue)
            case .sendState(let type): .sendState(type.rawValue)
            case .power(let action): .power(action.rawValue)
            }
        }
        let accounts = descriptor.accountGates.map { account -> GateWitness in
            switch account {
            case .action(let action): .action(action)
            }
        }
        return rooms + accounts
    }

    /// The JSON view of `value`.
    private static func view(_ value: JSONValue) throws -> JSONView {
        try JSONDocument.parse(value.encoded()).root
    }

    /// The string of `value`, `nil` for another kind.
    private static func text(_ value: JSONValue) -> String? {
        guard case .string(let text) = value else {
            return nil
        }
        return text
    }
}

extension MCPScenario {
    /// The rooms of the server's public directory (its first 500), as alice reads it.
    func publicRoomIDs() async throws -> Set<RoomId> {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/publicRooms", body: ["limit": 500]), as: world.alice.user
        ).requiring(status: 200..<300, path: "publicRooms")
        return Set(try response.document().root.member("chunk").elements().map { try $0.decode(RoomId.self, at: "room_id") })
    }

    /// The room `alias` names at the server.
    func roomID(ofAlias alias: String) async throws -> RoomId {
        let encoded = alias.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? alias
        let response = try await rig.tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/directory/room/\(encoded)"), as: world.alice.user)
            .requiring(status: 200..<300, path: "directory")
        return try response.document().root.decode(RoomId.self, at: "room_id")
    }

    /// alice's `m.direct` account data at the server, by person.
    func directChats() async throws -> [String: [String]] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(world.alice.user.userID.rawValue)/account_data/m.direct"), as: world.alice.user
        ).requiring(status: 200..<300, path: "m.direct")
        var chats: [String: [String]] = [:]
        for member in try response.document().root.members() {
            chats[member.key.rawValue] = try member.value.decode([String].self)
        }
        return chats
    }

    /// `user`'s membership in `room` as bob, who created it, reads it at the server; `nil` when the room has no member
    /// event of the user.
    func membershipAsBobReadsIt(of user: UserId, in room: RoomId) async throws -> String? {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(user.rawValue)"), as: world.bob)
        guard response.status != 404 else {
            return nil
        }
        return try response.requiring(status: 200..<300, path: "m.room.member").document().root.decode(String.self, at: "membership")
    }

    /// The join rule of `room` as bob reads it at the server.
    func joinRule(of room: RoomId) async throws -> String {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.join_rules/"), as: world.bob
        ).requiring(status: 200..<300, path: "join_rules")
        return try response.document().root.decode(String.self, at: "join_rule")
    }

    /// The actions of alice's `room` push rule for `room` at the server.
    func roomPushRuleActions(_ room: RoomId) async throws -> [String] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/pushrules/global/room/\(room.rawValue)/actions"), as: world.alice.user
        ).requiring(status: 200..<300, path: "pushrules")
        return try response.document().root.member("actions").elements().map { (try? $0.decode(String.self)) ?? "?" }
    }

    /// alice's devices as she reads them at the server.
    func aliceDevices() async throws -> [String] {
        let response = try await rig.tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), as: world.alice.user)
            .requiring(status: 200..<300, path: "devices")
        return try response.document().root.member("devices").elements().map { try $0.decode(String.self, at: "device_id") }
    }

    /// nio's bob posts the corpus JPEG in `room`, stating `extra` bytes more than it has.
    func postAttachment(in room: RoomId, statingExtraBytes extra: Int) async throws {
        let bob = try await nio(.bob)
        let file = try await parts.corpusFile(.jpeg)
        let size = try Data(contentsOf: file).count + extra
        let upload = try await bob.peer.send("ext_media_upload", ["path": .string(file.path(percentEncoded: false)), "content_type": "image/jpeg"])
        let content: JSONObject = [
            "msgtype": "m.image", "body": "photo.jpg", "url": .string(try upload.decode(String.self, at: "content_uri")),
            "info": ["mimetype": "image/jpeg", "size": .number(JSONNumber(Int64(size)))],
        ]
        _ = try await bob.peer.send("send_event", ["room": .string(room.rawValue), "type": "m.room.message", "content": .object(content)])
    }

    /// `fixture_room_gated`'s refusal of `gate` in `room`, `nil` when the gate held. A call the tool's rate bucket
    /// (`roomSettings`: 5 at once, then one every 3 minutes) refuses is made again once the rig's clocks moved past the
    /// next token, so many reads in a row read the gate.
    func roomGateRefusal(_ gate: String, in room: RoomId, through client: MCPClientPeer) async throws -> ToolCallRefusal? {
        let arguments: JSONObject = ["conversation": .string(room.rawValue), "gate": .string(gate), "wait_seconds": 0]
        let refusal = ToolCallRefusal(try await client.callTool("fixture_room_gated", arguments: arguments))
        guard refusal?.code == "rate_limited" else {
            return refusal
        }
        try await rig.advance(by: .seconds(180))
        return ToolCallRefusal(try await client.callTool("fixture_room_gated", arguments: arguments))
    }

    /// Makes the app's listener answer every message send with 403 from now on, as a server refusing it would.
    func refuseSends() async throws {
        guard owner == .app, let app = rig.launched.last(where: { $0.role == .app && !$0.system.hasExited }) else {
            throw MCPScenarioFailure.noRunningApp
        }
        _ = try await app.listener.addRule(
            ProxyMatch(method: .put, path: "^/_matrix/client/v3/rooms/[^/]+/send/"),
            .replace(.init(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refused by the test"])), forward: .never))
    }

    /// The names the agent's access requests' clients declared ("Calls itself").
    func requestNames() async throws -> [String] {
        let answer = try await agent.command("probe", ["probe": "agentRequests"])
        return try answer.member("requests").elements().compactMap { try? $0.decode(String.self, at: "declaredName") }
    }
}
