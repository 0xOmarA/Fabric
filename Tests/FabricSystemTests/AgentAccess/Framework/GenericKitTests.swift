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
/// kind, a command case runs under either owner, a step whose command the server refuses fails at once, and the
/// two-account world reaches each server through its own listener. So a broken kit piece fails here, not silently in
/// the generic tests. The generated suites run exactly the index's cases once per body function and era, and a generic
/// case runs holding one of the process's generic case slots. The tests that run a case each build their own
/// `ProcessRig`, scratch scope and `ServerFarm` tenant (`MCPScenario.with`), so the suite runs without `.serialized`;
/// each holds a generic case slot while it runs (`.genericCaseSlot`, its reason at `GenericCaseSlots`).
@Suite(.scratchDirectory, .genericCaseSlot)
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

    /// The generated suites of `Generic/Generated/` run what one suite per body over `GenericCases.all` ran (W12.7f): for
    /// each body file of `Generic/` (which declares no test of its own) and each of its functions, one generated test per
    /// provider of the index over that provider's `toolCases` in both eras, calling that function. So together they
    /// cover `GenericCases.all` once per body function and era, none left out and none run twice. The suites are read as
    /// the compiler reads them, so a suite that skips a provider, names another provider's cases, calls another body or
    /// leaves out an era fails here. The body files are found beside this file (Framework/), in Generic/. AA-G23's body
    /// crosses `MCPOwner` by one function per owner, so it has exactly one per owner, in `MCPOwner`'s order.
    @Test func generatedSuitesCoverEveryCaseOfEveryBody() throws {
        // Arrange
        let generic = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Generic", directoryHint: .isDirectory)
        let bodies = try GenericSuiteSource.bodies(in: generic)
        let providers = Dictionary(uniqueKeysWithValues: ToolCaseIndex.providers.map { (String(describing: $0), $0) })
        let eras = [MCPClientEra.modern, .legacy]

        // Act
        let generated = try GenericSuiteSource.generatedTests(in: generic.appending(path: "Generated", directoryHint: .isDirectory))
        let covered = generated.flatMap { test in
            (providers[test.provider]?.toolCases ?? []).flatMap { toolCase in
                test.eras.map { "\(test.body).\(test.function) \(toolCase.testDescription) \($0.rawValue)" }
            }
        }

        // Assert
        let expected = bodies.flatMap { body in
            body.functions.flatMap { function in
                GenericCases.all.flatMap { toolCase in eras.map { "\(body.name).\(function) \(toolCase.testDescription) \($0.rawValue)" } }
            }
        }
        #expect(bodies.map(\.name) == [
            "AnnotationsGeneric",
            "OperationStatusGeneric",
            "ResultSizeGeneric",
            "SchemasGeneric",
            "UntrustedTextGeneric",
        ])
        #expect(MCPOwner.allCases.map(OperationStatusGeneric.bodyFunction(of:)) == bodies.first { $0.name == "OperationStatusGeneric" }?.functions)
        #expect(bodies.allSatisfy { !$0.functions.isEmpty && !$0.declaresTests })
        #expect(generated.filter { providers[$0.provider] == nil }.map(\.provider) == [])
        #expect(covered.sorted() == expected.sorted())
    }

    /// A case whose tool submits a command leaves its shared untrusted-text world behind, since that family's reads assert
    /// on the world's marked state: `set_display_name` replaces alice's marked display name, so a `get_my_profile` that
    /// leased the same world after it would read no marker. Run alone, the second case would lease the world the first
    /// one gave back.
    @Test func aCommandCaseLeavesItsUntrustedTextWorldToNoLaterRead() async throws {
        // Arrange
        // Act
        // Assert
        try await UntrustedTextGeneric.untrustedTextStaysInDataFields(toolCase: SetDisplayNameToolTests.toolCase, era: .modern)
        try await UntrustedTextGeneric.untrustedTextStaysInDataFields(toolCase: GetMyProfileToolTests.toolCase, era: .modern)
    }

    /// A case of a suite that carries `.genericCaseSlot` runs holding a slot, so a generic body it calls runs; outside
    /// one, the body refuses at once with `notHeld`, before it builds a rig.
    @Test func aCaseOfTheSuiteRunsHoldingAGenericCaseSlot() async throws {
        // Arrange
        let outside = Task.detached { () -> GenericCaseSlotFailure? in
            do throws(GenericCaseSlotFailure) {
                try GenericCaseSlots.required()
                return nil
            } catch {
                return error
            }
        }

        // Act
        let refusedOutside = await outside.value

        // Assert
        #expect(GenericCaseSlots.holdsSlot)
        #expect(throws: Never.self) { try GenericCaseSlots.required() }
        #expect(refusedOutside == .notHeld)
    }

    /// On a pool of one slot, a second run waits until the first gives its slot back: the pool counts it waiting before
    /// its body starts, and it runs holding the slot once the first ends, after which no slot is held.
    @Test func aRunWaitsWhileEverySlotIsHeld() async throws {
        // Arrange
        let pool = HarnessPool(capacity: 1, environment: .current)
        let (secondRan, ran) = AsyncStream<Void>.makeStream()

        // Act
        let (winner, second) = try await GenericCaseSlots.run(in: pool) { () async -> (SlotRaceWinner?, Task<Bool, any Error>) in
            let second = Task {
                try await GenericCaseSlots.run(in: pool) { () async -> Bool in
                    ran.yield()
                    return GenericCaseSlots.holdsSlot
                }
            }
            return (await Self.firstOf(pool: pool, secondRan: secondRan), second)
        }
        let secondHeld = try await second.value
        let heldAfter = await pool.heldSlots

        // Assert
        #expect(winner == .secondWaits)
        #expect(secondHeld)
        #expect(heldAfter == 0)
    }

    /// Which side of `firstOf(pool:secondRan:)` came first.
    private enum SlotRaceWinner: Sendable, Equatable {
        /// The pool counted the second run as waiting.
        case secondWaits
        /// The second run's body started.
        case secondRan
    }

    /// Whichever comes first: `pool` counting one waiting caller, or `secondRan` delivering the second run's start; the
    /// other side is cancelled, so the race ends either way. `nil` only when both sides end empty.
    private static func firstOf(pool: HarnessPool, secondRan: AsyncStream<Void>) async -> SlotRaceWinner? {
        await withTaskGroup(of: SlotRaceWinner?.self) { group in
            group.addTask {
                switch await pool.untilWaiting(atLeast: 1) {
                case .reached: .secondWaits
                case .cancelled: nil
                }
            }
            group.addTask {
                for await _ in secondRan {
                    return .secondRan
                }
                return nil
            }
            let winner = await group.next() ?? nil
            group.cancelAll()
            return winner
        }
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
            let client = try await kit.client(.readAndSend, asks: .nothing)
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
    /// media, a handle and a cursor well-formed ones nobody was given, a snake_case code the kit's own), text a fresh
    /// name and a file input the corpus JPEG; a leaf of another shape (an object of other members, a string whose
    /// grammar no rule knows, an array) stops the case with the tool and member named, never a guessed value.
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
            (["type": "string", "pattern": "^[a-z][a-z0-9_]*$"], .literal("kit_code")),
            (["type": "object", "properties": ["x": ["type": "string"]]], nil),
            (["type": "string", "pattern": "^[0-9]+$"], nil),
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
    /// directory with the directory entries, the knock-only room alice is not in, the room alice left, the room she
    /// muted, the untrusted markers (the plain room named with its marker, alice's own display name a marker, the
    /// invitation that carries a marker reason, the directory room whose name, topic and alias are markers, found by the
    /// tenant's search term)
    /// and the long-message room alice joined. Parts built after the seeding write into the seeded rooms (the markers'
    /// message and bob's new display name), so the seeded messages are the server's in their recorded order, not
    /// necessarily its newest.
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
            let markers = try await parts.untrustedMarkers()
            let searched = try await kit.directoryChunks(matching: kit.rig.tenant.name(""))
            let ownName = try await kit.rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(alice.userID.rawValue)/displayname"), as: kit.world.bob
            ).requiring(status: 200..<300, path: "profile").document().root.decode(String.self, at: "displayname")

            // Assert
            #expect(try await kit.roomEvents(in: encrypted).contains { $0.type == "m.room.encryption" && $0.isState })
            #expect(try await kit.roomEvents(in: direct).contains { $0.type == "m.room.encryption" && $0.isState })
            #expect(try await kit.directChats() == [kit.world.bob.userID.rawValue: [direct.rawValue]])
            for room in [kit.world.plainRoom, encrypted] {
                let seeded = await parts.seededMessages(in: room)
                #expect(seeded.count == 30)
                #expect(Set(seeded.map(\.kind)) == [.text, .mention, .reply, .threadReply, .edit, .reaction, .image, .long])
                let recorded = seeded.map(\.eventID)
                #expect(try await kit.eventIDs(in: room).filter(Set(recorded).contains) == recorded)
            }
            #expect(decrypted == 29)
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.pendingInvitation)) == "invite")
            #expect(aliased == (try await parts.room(.publicRoom)))
            #expect(directory.isSuperset(of: [try await parts.room(.publicRoom)] + (try await parts.directoryEntries()).map(\.room)))
            #expect(try await kit.joinRule(of: parts.room(.knockOnlyRoom)) == "knock")
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.knockOnlyRoom)) == nil)
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.leftRoom)) == "leave")
            #expect(try await kit.roomPushRuleActions(parts.room(.mutedRoom)) == [])
            #expect(try await kit.stateText("m.room.name", member: "name", in: kit.world.plainRoom) == markers.text(.roomName))
            #expect(ownName == markers.text(.ownDisplayName))
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.untrustedMarkers)) == "invite")
            #expect(try await kit.membershipAsBobReadsIt(of: alice.userID, in: parts.room(.longMessageRoom)) == "join")
            let marked = searched.filter { ($0["name"] ?? "").contains(markers.text(.publicRoomName)) }
            #expect(marked.map { $0["topic"] } == [markers.text(.publicRoomTopic)])
            #expect(marked.map { $0["alias"]?.contains(markers.text(.publicRoomAlias)) } == [true])
        }
    }

    /// `.directorySearchTerm` binds to the tenant's `-<tag>`, which the directory matches in the world's public room and
    /// both directory entries (built by the bind), and `.eventCursorBeforeSetup` to a cursor of the caller taken before
    /// the setup: `wait_for_events`' registered case bound through its caller returns the setup's message, while a bind
    /// without a caller leaves `after` out.
    @Test func searchTermAndEventCursorBindToWhatTheCaseReads() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read, asks: .nothing)
            let listing = try await client.listing()
            let search = try ListedTool.named("search_public_rooms", in: listing)
            let wait = try ListedTool.named("wait_for_events", in: listing)

            // Act
            let term = try await kit.bind(SearchPublicRoomsToolTests.toolCase, for: search).arguments["query"]
            let found = try await kit.directoryChunks(matching: kit.rig.tenant.name("")).compactMap { $0["id"] }
            let uncalled = try await kit.bind(WaitForEventsToolTests.toolCase, for: wait, runningSetup: false).arguments
            let bound = try await kit.bind(WaitForEventsToolTests.toolCase, for: wait, caller: client).arguments
            let answer = try await client.callTool("wait_for_events", arguments: bound).member("structured")
            try await client.disconnect()
            await client.stop()

            // Assert
            let rooms = [try await kit.parts.room(.publicRoom)] + (try await kit.parts.directoryEntries()).map(\.room)
            #expect(term == .string(kit.rig.tenant.name("")))
            #expect(Set(found).isSuperset(of: rooms.map(\.rawValue)))
            #expect(uncalled["after"] == nil)
            #expect(bound["after"].flatMap(Self.text) != nil)
            let previews = try answer.member("events").elements().compactMap { try? $0.member("message").decode(String.self, at: "text_preview") }
            #expect(previews == [kit.value(of: .tenantName("Wait case"))])
        }
    }

    /// Every registered case binds to the world with no `CaseRunFailure`, and so does every served tool with nothing
    /// registered, its required members all synthesised: a room or a user ID no case registers is the world's, never
    /// `noSynthesisRule`. The scratch pool grows when cases take more rooms than it holds.
    @Test func everyCaseAndEveryUnregisteredToolBinds() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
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

    /// A membership witness chooses the membership it moves alice to by the gate's allowed set: to hold, one in the set
    /// (joined first, then invited, then left); to fail, one outside it (joined first, then left, then invited); a
    /// pending invitation holds invited and fails joined; a side no reachable membership is on has none.
    @Test func membershipWitnessesChooseByTheAllowedSet() {
        // Arrange
        let witnesses: [GateWitness] = [
            .membership([.invited]), .membership([.joined]), .membership([.joined, .left]), .membership([]), .membership([.joined, .invited, .left]),
            .pendingInvite,
        ]

        // Act
        let choices = witnesses.map { witness in
            [true, false].map { holds in witness.membership(holds: holds)?.rawValue ?? "none" }.joined(separator: "/")
        }

        // Assert
        #expect(choices == ["invited/joined", "joined/left", "joined/invited", "none/joined", "joined/none", "invited/joined"])
    }

    /// Every gate case the served catalog declares has a witness and a reading below (a send or state witness reads
    /// any event type the same way, so one type stands for its case; each power key and each membership set reads on
    /// its own), every `AccountAction` a classification that agrees with 17.6's named cases; and each room witness, run
    /// through `make` for both sides in one room, flips its fact as a tool declaring the gate reads it: refused with
    /// exactly the false side's code and fact, then answered as the tool answers past its gates (no refusal, or for
    /// `read_messages` around an event the room never placed, `event_not_found`, which its run gives only after the
    /// gate held). The membership sets move alice through bob's kick and invite and her joining and leaving.
    @Test func gateWitnessesFlipTheirFacts() async throws {
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
        let declared = Set(try catalog.descriptors.flatMap { try GateWitness.witnesses(of: $0) })
        let readings = Self.witnessReadings
        let unread = declared.filter { witness in
            if case .action = witness {
                return false
            }
            return !readings.contains { Self.reads($0.witness, for: witness) }
        }
        #expect(unread.isEmpty, "declared gate cases no reading covers: \(unread)")
        #expect(declared.isSuperset(of: readings.map(\.witness)))
        #expect([AccountAction.sendText, .joinRoom, .browseDirectory, .markRead, .acceptInvite, .declineInvite, .leave].allSatisfy {
            AccountActionWitness.of($0) == .universal
        })
        #expect([AccountAction.searchUsers, .startDirectChat, .searchDirectory, .setDisplayName].allSatisfy {
            AccountActionWitness.of($0) != .universal
        })
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let room = try await kit.witnessRoom()
            try await kit.asBob("PUT", "/_matrix/client/v3/rooms/\(room.rawValue)/state/app.fabric.fixture/", Self.fixtureState)
            try await kit.settle()

            // Act
            var observed: [String] = []
            for reading in readings {
                for holds in [false, true] {
                    try await kit.make(reading.witness, holds: holds, in: room)
                    let refusal = try await kit.gateRefusal(reading.tool, reading.arguments, in: room, through: client)
                    let answer = refusal == reading.refusal ? "refused by its fact" : refusal == reading.held ? "holds" : "answered \(String(describing: refusal))"
                    observed.append("\(reading.witness) \(holds): \(answer)")
                }
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(observed == readings.flatMap { ["\($0.witness) false: refused by its fact", "\($0.witness) true: holds"] })
        }
    }

    /// Each event trigger, fired once, makes a `wait_for_events` after the cursor before it return its kind.
    @Test func eventTriggersProduceTheirKinds() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.read, asks: .nothing)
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
            let client = try await kit.client(.readAndSend, asks: .nothing)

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
            let client = try await kit.client(.readAndSend, asks: .nothing)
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
                let client = try await kit.client(.read, profile: profile, asks: .nothing)
                names.append(contentsOf: try await kit.requestNames())
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(Set(names).isSuperset(of: profiles.map(\.declaration.name)))
        }
    }

    /// `StandardWorld(.twoAccounts)` (agent access 7.8): alice2 is a user of the second server, and every host sends
    /// each account's requests to its own server's listener: alice2's syncs reach only the listeners in front of the
    /// second server, alice's only those in front of the first, for each owner.
    @Test(arguments: MCPOwner.allCases)
    func twoAccountsReachTheirOwnServers(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner, accounts: .twoAccounts) { kit in
            // Arrange
            let alice = kit.world.alice.user.accessToken
            let alice2 = try #require(kit.world.alice2)
            try await kit.rig.settle()

            // Act
            var first: [String?] = []
            var second: [String?] = []
            for host in kit.rig.launched {
                first += try await host.listener.log().filter { $0.path == SystemSync.path }.map(\.accessToken)
                for listener in host.otherListeners {
                    second += try await listener.log().filter { $0.path == SystemSync.path }.map(\.accessToken)
                }
            }

            // Assert
            #expect(alice2.user.userID.server.rawValue == WorldAccounts.secondServerName)
            #expect(kit.world.secondServer?.serverName == WorldAccounts.secondServerName)
            #expect(Set(first) == [alice])
            #expect(Set(second) == [alice2.user.accessToken])
        }
    }

    /// The fixture state's content `fixture_room_gated`'s `send_state` sets, which bob sets first in the witness room so
    /// the call answers `already_done` where its gates hold, and posts no step.
    private static let fixtureState: JSONObject = ["marker": "fixture"]

    /// An event ID no room placed: `read_messages` around it answers `event_not_found` from the store once its gate
    /// held, never filling the gap a rejoin leaves, which waits on the rig's clock.
    private static let unplacedEvent = "$W12-7hNoRoomPlacedThisEvent"

    /// The room witnesses the witness test runs, in order (each leaves alice where the next starts from), each with the
    /// tool call that reads its gate and the refusal its false side gives: the power keys, the message and fixture
    /// state levels and the `[.invited]` membership through `fixture_room_gated`, the `[.joined]` membership through its
    /// `send_state` (with the fixture state level held), `[.joined, .left]` through `read_messages` and the pending
    /// invitation through `respond_to_invite`, whose declining runs last.
    private static var witnessReadings: [WitnessReading] {
        let levels = "\(GateWitness.above)/\(SeparatedPowers.alice)"
        let notPermitted = { (key: String) in ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:\(key):\(levels)") }
        let notIn = ToolCallRefusal(code: "not_in_conversation", fact: nil)
        let powers = ["invite", "kick", "ban", "redact"].map { key in
            WitnessReading(witness: .power(key), tool: "fixture_room_gated", arguments: ["gate": .string("power_\(key)"), "wait_seconds": 0], refusal: notPermitted(key))
        }
        return powers + [
            WitnessReading(
                witness: .sendEvent("m.room.message"), tool: "fixture_room_gated", arguments: ["gate": "send_event", "wait_seconds": 0],
                refusal: notPermitted("m.room.message")),
            WitnessReading(
                witness: .sendState("app.fabric.fixture"), tool: "fixture_room_gated", arguments: ["gate": "send_state", "wait_seconds": 0],
                refusal: notPermitted("app.fabric.fixture")),
            WitnessReading(witness: .membership([.joined]), tool: "fixture_room_gated", arguments: ["gate": "send_state", "wait_seconds": 0], refusal: notIn),
            WitnessReading(
                witness: .membership([.joined, .left]), tool: "read_messages", arguments: ["around": .string(Self.unplacedEvent)], refusal: notIn,
                held: ToolCallRefusal(code: "event_not_found", fact: nil)),
            WitnessReading(witness: .membership([.invited]), tool: "fixture_room_gated", arguments: ["gate": "membership", "wait_seconds": 0], refusal: notIn),
            WitnessReading(
                witness: .pendingInvite, tool: "respond_to_invite", arguments: ["response": "decline", "wait_seconds": 0],
                refusal: ToolCallRefusal(code: "no_pending_invite", fact: nil)),
        ]
    }

    /// Whether a reading of `reading` covers the declared `witness`: the same witness, or a send or state witness of
    /// another event type, which the witness sets and the gate reads by the same key.
    private static func reads(_ reading: GateWitness, for witness: GateWitness) -> Bool {
        switch (reading, witness) {
        case (.sendEvent, .sendEvent), (.sendState, .sendState): true
        default: reading == witness
        }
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

    /// The directory's rooms whose name, topic or alias holds `term` as alice reads them at the server, each as its
    /// `id`, `name`, `topic` and `alias` (the canonical alias) where it has them.
    func directoryChunks(matching term: String) async throws -> [[String: String]] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/publicRooms", body: ["limit": 500, "filter": ["generic_search_term": .string(term)]]),
            as: world.alice.user
        ).requiring(status: 200..<300, path: "publicRooms")
        return try response.document().root.member("chunk").elements().map { chunk in
            var read: [String: String] = [:]
            for (key, member) in [("id", "room_id"), ("name", "name"), ("topic", "topic"), ("alias", "canonical_alias")] {
                read[key] = try? chunk.decode(String.self, at: JSONKey(member))
            }
            return read
        }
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

    /// The IDs of `room`'s newest 100 events at the server as alice reads them, oldest first.
    func eventIDs(in room: RoomId) async throws -> [String] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "100"]),
            as: world.alice.user
        ).requiring(status: 200..<300, path: "messages")
        return try response.document().root.member("chunk").elements().reversed().map { try $0.decode(String.self, at: "event_id") }
    }

    /// The text `member` of `room`'s state event of `type` with the empty state key, as alice reads it at the server.
    func stateText(_ type: String, member: String, in room: RoomId) async throws -> String {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/"), as: world.alice.user
        ).requiring(status: 200..<300, path: type)
        return try response.document().root.decode(String.self, at: JSONKey(member))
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

    /// The refusal of `tool` called in `room` with `arguments`, `nil` when the call is not refused. A call the tool's
    /// rate bucket refuses (`fixture_room_gated`'s `roomSettings`: 5 at once, then one every 3 minutes) is made again
    /// once the rig's clocks moved past the next token, so many reads in a row read the gate.
    func gateRefusal(_ tool: String, _ arguments: JSONObject, in room: RoomId, through client: MCPClientPeer) async throws -> ToolCallRefusal? {
        var arguments = arguments
        arguments["conversation"] = .string(room.rawValue)
        let refusal = ToolCallRefusal(try await client.callTool(tool, arguments: arguments))
        guard refusal?.code == "rate_limited" else {
            return refusal
        }
        try await rig.advance(by: .seconds(180))
        return ToolCallRefusal(try await client.callTool(tool, arguments: arguments))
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

/// How the witness test reads one room witness's fact: the tool declaring the gate, its arguments besides the
/// conversation, the refusal the fact's false side gives and the answer its true side gives (`nil`: no refusal).
private struct WitnessReading {
    /// The witness.
    let witness: GateWitness
    /// The tool called.
    let tool: String
    /// The arguments, the conversation added per room.
    let arguments: JSONObject
    /// The refusal when the fact fails.
    let refusal: ToolCallRefusal
    /// The refusal when the fact holds, the tool's own past its gates; `nil` when the call is not refused.
    let held: ToolCallRefusal?

    /// A reading.
    init(witness: GateWitness, tool: String, arguments: JSONObject, refusal: ToolCallRefusal, held: ToolCallRefusal? = nil) {
        self.witness = witness
        self.tool = tool
        self.arguments = arguments
        self.refusal = refusal
        self.held = held
    }
}

/// The generic tests' body files and generated suites as their source text declares them, read the way the compiler
/// reads them, so `GenericKitTests` checks what the generated suites run rather than what the generator meant to write.
enum GenericSuiteSource {
    /// One body file of `Generic/`: an enum whose `static func <name>(toolCase: ToolCase, era: MCPClientEra` functions
    /// the generated suites call.
    struct Body: Sendable {
        /// The file's and the enum's name.
        let name: String
        /// Its body functions, in file order.
        let functions: [String]
        /// Whether the file declares a `@Test` of its own.
        let declaresTests: Bool
    }

    /// One generated test: the body function it calls, the provider whose cases it takes and the eras it crosses.
    struct GeneratedTest: Sendable {
        /// The body it calls.
        let body: String
        /// The body function it calls.
        let function: String
        /// The provider named in its arguments.
        let provider: String
        /// The eras of its arguments.
        let eras: [MCPClientEra]
    }

    /// Why a generated suite could not be read.
    enum KitFailure: Error, Equatable {
        /// A `@Test` of the file is not the generated shape: arguments, signature and the one body call.
        case unreadTest(file: String)
        /// The test's own name, the function it calls and the folder's body disagree.
        case mismatchedCall(file: String, test: String)
        /// The eras of a test's arguments name an era `MCPClientEra` does not have.
        case unknownEra(file: String, era: String)
    }

    /// The body files of `folder` (`Generic/`), sorted by name: each `<Body>.swift` not named `*Tests.swift`.
    static func bodies(in folder: URL) throws -> [Body] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasSuffix(".swift") && !$0.hasSuffix("Tests.swift") }.sorted()
        return try names.map { file in
            let text = try String(contentsOf: folder.appending(path: file), encoding: .utf8)
            let functions = text.matches(of: #/(?m)^[ \t]*static[ \t]+func[ \t]+(\w+)[ \t]*\(\s*toolCase:[ \t]*ToolCase[ \t]*,\s*era:[ \t]*MCPClientEra\b/#)
                .map { String($0.output.1) }
            return Body(name: String(file.dropLast(".swift".count)), functions: functions, declaresTests: text.contains("@Test"))
        }
    }

    /// Every generated test of `folder` (`Generic/Generated/`): each `<Body>/*.swift` file's `@Test`s, each of which
    /// must take `<Provider>.toolCases` and an era list, and call `<Body>.<its own name>(toolCase: toolCase, era: era)`.
    static func generatedTests(in folder: URL) throws -> [GeneratedTest] {
        let manager = FileManager.default
        var tests: [GeneratedTest] = []
        for body in try manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted() {
            let bodyFolder = folder.appending(path: body, directoryHint: .isDirectory)
            for file in try manager.contentsOfDirectory(atPath: bodyFolder.path(percentEncoded: false)).sorted() where file.hasSuffix(".swift") {
                let text = try String(contentsOf: bodyFolder.appending(path: file), encoding: .utf8)
                let shaped = text.matches(
                    of: #/@Test\(arguments:[ ]*(\w+)\.toolCases,[ ]*\[([^\]]*)\]\)\s*func[ ]+(\w+)\(toolCase: ToolCase, era: MCPClientEra\) async throws \{[^{}]*?try await (\w+)\.(\w+)\(toolCase: toolCase, era: era\)[^{}]*\}/#)
                guard shaped.count == text.ranges(of: "@Test").count else {
                    throw KitFailure.unreadTest(file: "\(body)/\(file)")
                }
                for match in shaped {
                    let (_, provider, eraList, name, calledBody, calledFunction) = match.output
                    guard calledBody == body, calledFunction == name else {
                        throw KitFailure.mismatchedCall(file: "\(body)/\(file)", test: String(name))
                    }
                    let eras = try eraList.split(separator: ",").map { item in
                        let era = item.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "MCPClientEra", with: "")
                        guard era.hasPrefix("."), let value = MCPClientEra.allCases.first(where: { "." + String(describing: $0) == era }) else {
                            throw KitFailure.unknownEra(file: "\(body)/\(file)", era: era)
                        }
                        return value
                    }
                    tests.append(GeneratedTest(body: body, function: String(name), provider: String(provider), eras: eras))
                }
            }
        }
        return tests
    }
}
