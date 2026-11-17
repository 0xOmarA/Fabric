import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// Resources and the push routes (agent access 9, 8.6, 10.1): reads run the mirrored tool's dispatch, so an unapproved
/// client's first read records its request and answers `-31001`; every failure answers its fixed JSON-RPC code per era;
/// only account-level resources are listed; subscriptions are acknowledged before approval and served from approval on,
/// for the URIs the grant covers.
@Suite(.scratchDirectory)
struct ResourceTests {
    /// The tools and resources.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog(
            entries: [
                .tool(NameLength.self), .tool(GatedRoomRead.self), .eventKind(ProbeMessage.self), .eventKind(MessagesMissingEvent.self),
                .resource(ProbeAccountResource.self), .resource(ProbeConversationResource.self),
            ])
    }

    /// Alice's first account under Read Only.
    private static let aliceGrant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)

    /// The facts: alice joined the design room as an admin; a strict room needs power 50 to rename.
    private static func facts() throws -> FixedFacts {
        FixedFacts(
            accounts: [AccessWorld.aliceKey: AccessWorld.member()],
            rooms: [
                AccessWorld.room: try AccessWorld.joined(levels: #"{"users":{"@alice:example.org":100}}"#),
                try RoomId("!strict:example.org"): try AccessWorld.joined(levels: #"{"events":{"m.room.name":50}}"#),
            ])
    }

    /// A read of `uri` in `era`.
    private static func read(_ uri: String, era: MCPEra = .modern) -> ResourceReadRequest {
        ResourceReadRequest(uri: uri, peer: RequestPeer(era: era, capabilities: .none, declaredClient: nil), inputResponses: [:], requestState: nil)
    }

    /// The member `key` of an object value.
    private static func member(_ value: JSONValue?, _ key: JSONKey) -> JSONValue? {
        guard case .object(let object)? = value else {
            return nil
        }
        return object[key]
    }

    /// The fault of a failed read.
    private static func fault(_ outcome: ReadOutcome) -> MCPFault? {
        guard case .failed(let fault) = outcome else {
            return nil
        }
        return fault
    }

    /// AA 4.4 step 2 for reads: an unapproved client's first `resources/read` records its request and answers `-31001`
    /// with the request's code, whatever it names; a read 10 minutes later only refreshes the row.
    @Test func unapprovedFirstReadRecordsTheRequestAndAnswersNotApproved() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(try Self.catalog(), grants: FixedGrants(standings: [:]), facts: try Self.facts())
        let peer = AccessWorld.measuredPeer()

        // Act
        let first = await server.readResource(Self.read("fabric://account/%40alice%3Aexample.org/conversations"), for: peer)
        let unknown = await server.readResource(Self.read("fabric://nothing"), for: peer)
        let writes = world.requests.recorded

        // Assert
        #expect(Self.fault(first)?.code == .notApproved)
        #expect(Self.fault(unknown)?.code == .notApproved)
        guard case .recorded(let fields) = writes.first else {
            Issue.record("no request row was recorded")
            return
        }
        #expect(writes.count == 1)
        #expect(Self.fault(first)?.message.contains(fields.code.text) == true)
        await world.finish()
    }

    /// 10.1's resource table per era: a room the grant cannot see reads exactly as an unknown resource (`-32602`
    /// modern, `-32002` legacy), a gate refusal is `-31006`, an unknown URI is not found, and a read that runs answers
    /// its tool's output as JSON text, uncached for a template-only resource.
    @Test func readFailuresAnswerTheirCodePerEra() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(
            try Self.catalog(), grants: FixedGrants(standings: ["approved": AccessWorld.approved([Self.aliceGrant])]), facts: try Self.facts())
        let peer = AccessWorld.peer()
        let base = "fabric://account/%40alice%3Aexample.org/conversation/"

        // Act
        let hiddenModern = await server.readResource(Self.read(base + "%21elsewhere%3Aexample.org"), for: peer)
        let hiddenLegacy = await server.readResource(Self.read(base + "%21elsewhere%3Aexample.org", era: .legacy(.legacy)), for: peer)
        let refused = await server.readResource(Self.read(base + "%21strict%3Aexample.org"), for: peer)
        let unknown = await server.readResource(Self.read("fabric://nothing"), for: peer)
        let read = await server.readResource(Self.read(base + "!design:example.org"), for: peer)

        // Assert
        #expect(Self.fault(hiddenModern)?.code == .invalidParams)
        #expect(Self.fault(hiddenLegacy)?.code == .resourceNotFound)
        #expect(Self.fault(refused)?.code == .refused)
        guard case .notFound = unknown else {
            Issue.record("an unknown URI read \(unknown)")
            return
        }
        guard case .contents(let contents, let lifetime) = read else {
            Issue.record("the read did not answer contents: \(read)")
            return
        }
        #expect(lifetime == .uncached)
        #expect(Self.member(contents.first, "uri") == .string(base + "%21design%3Aexample.org"))
        #expect(Self.member(contents.first, "text") == .string(#"{"room":"!design:example.org"}"#))
        await world.finish()
    }

    /// Only account-level resources are listed, once per granted account and named by the user's own ID; nothing is
    /// listed before approval; every template is listed whatever the standing.
    @Test func listingNamesOnlyAccountLevelResources() async throws {
        // Arrange
        let world = CommandWorld()
        let grants = FixedGrants(standings: ["approved": AccessWorld.approved([Self.aliceGrant])])
        let server = world.server(try Self.catalog(), grants: grants, facts: try Self.facts())

        // Act
        let approved = try await server.listResources(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let unapproved = try await server.listResources(for: AccessWorld.measuredPeer(), page: ListPage(cursor: nil))
        let templates = try await server.listResourceTemplates(for: AccessWorld.measuredPeer(), page: ListPage(cursor: nil))

        // Assert
        #expect(approved.resources.map { Self.member($0, "uri") } == [.string("fabric://account/%40alice%3Aexample.org/conversations")])
        #expect(Self.member(approved.resources.first, "title") == .string("Conversations of @alice:example.org"))
        #expect(unapproved.resources.isEmpty)
        #expect(templates.templates.count == 2)
        await world.finish()
    }

    /// `resources/list` pages (7.1): one account-level resource over nine granted accounts lists nine resources, at
    /// the fixture host's size of 8 a page of eight with a cursor and a page of one without, each account's once.
    @Test func resourceListingPagesOverManyAccounts() async throws {
        // Arrange
        let world = CommandWorld()
        let grants = try (1...9).map { number in
            AccessWorld.grant(try UserId("@user\(number):example.org"), key: try AccountKey(String(repeating: String(number), count: 32)), scope: .read)
        }
        let standing = AccessWorld.approved(grants)
        let server = world.server(
            try Self.catalog(), grants: FixedGrants(standings: ["approved": standing]), facts: try Self.facts(), listPageSize: .fixtureCatalog)

        // Act
        let first = try await server.listResources(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let second = try await server.listResources(for: AccessWorld.peer(), page: ListPage(cursor: first.next))

        // Assert
        #expect(first.resources.count == 8)
        #expect(first.next != nil)
        #expect(second.resources.map { Self.member($0, "uri") } == [.string("fabric://account/%40user9%3Aexample.org/conversations")])
        #expect(second.next == nil)
        await world.finish()
    }

    /// Subscriptions before approval (12.2, AA-S2): a feed opened by an unapproved client gets nothing when an event
    /// touches its URI; once approved it gets `tools/list_changed` and `resources/list_changed` and then the update,
    /// without listening again; a URI the grant does not cover never gets one.
    @Test func subscriptionsBeforeApprovalAreServedFromApprovalOn() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try Self.catalog()
        let journal = MemoryJournal()
        let grants = SwitchableGrants()
        let server = world.server(catalog, grants: grants, facts: try Self.facts(), events: world.hub(catalog, journal: journal))
        let subscribed = "fabric://account/%40alice%3Aexample.org/conversations"
        let interest = ChangeInterest(lists: [.tools, .resources], resources: .only([subscribed, "fabric://account/%40bob%3Aexample.org/conversations"]))
        let feed = await server.changes(for: AccessWorld.peer(), interest: interest)
        let received = ReceivedChanges()
        let consumer = world.time.activity.root("test.feed") {
            for await change in feed {
                received.append(change)
            }
        }
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await server.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .zero)
        let beforeApproval = received.all

        // Act
        grants.set(AccessWorld.approved([Self.aliceGrant]))
        try await server.accessChanged()
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await server.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .zero)
        let afterApproval = received.all
        consumer.cancel()
        await consumer.value

        // Assert
        #expect(beforeApproval.isEmpty)
        #expect(afterApproval == [.listChanged(.tools), .listChanged(.resources), .resourceUpdated(uri: subscribed)])
        await world.finish()
    }

    /// `resources/updated` is coalesced to one per URI per second on the injected clock: a second change within the
    /// second goes when the second ends, once. Each message changes two URIs (the account's events resource and its
    /// conversation list), and each is coalesced on its own.
    @Test func updatesOfOneURIAreCoalescedPerSecond() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try Self.catalog()
        let journal = MemoryJournal()
        let server = world.server(
            catalog, grants: FixedGrants(standings: ["approved": AccessWorld.approved([Self.aliceGrant])]), facts: try Self.facts(),
            events: world.hub(catalog, journal: journal))
        let feed = await server.changes(for: AccessWorld.peer(), interest: ChangeInterest(lists: [], resources: .every))
        let received = ReceivedChanges()
        let consumer = world.time.activity.root("test.feed") {
            for await change in feed {
                received.append(change)
            }
        }

        // Act
        for _ in 0..<3 {
            journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
            await server.journalChanged(AccessWorld.aliceKey)
        }
        await world.time.advance(by: .milliseconds(999))
        let withinTheSecond = Self.updates(in: received.all)
        await world.time.advance(by: .milliseconds(1))
        let afterTheSecond = Self.updates(in: received.all)
        consumer.cancel()
        await consumer.value

        // Assert
        #expect(withinTheSecond == [Self.events: 1, Self.conversations: 1])
        #expect(afterTheSecond == [Self.events: 2, Self.conversations: 2])
        await world.finish()
    }

    /// Alice's events resource.
    private static let events = "fabric://account/\(URITemplate.percentEncode(AccessWorld.alice.rawValue))/events"
    /// Alice's conversation list.
    private static let conversations = "fabric://account/\(URITemplate.percentEncode(AccessWorld.alice.rawValue))/conversations"

    /// How many `resources/updated` each URI got in `changes`.
    private static func updates(in changes: [ServerChange]) -> [String: Int] {
        changes.reduce(into: [:]) { counts, change in
            if case .resourceUpdated(let uri) = change {
                counts[uri, default: 0] += 1
            }
        }
    }

    /// AA-T9's `person_blocked` leg: a person the account ignores is refused before anything is planned, the error's
    /// text starts with its code, and a read that hits it answers `-31006`.
    @Test func ignoredPersonIsPersonBlocked() async throws {
        // Arrange
        let ignored = MemoryIgnored()
        ignored.set(AccessWorld.aliceKey, [AccessWorld.bob])

        // Act
        let blocked = await EventHubTests.attempt { () throws(ToolError) in
            try await PersonBlocking.check(AccessWorld.bob, on: AccessWorld.aliceKey, ignored: ignored)
        }
        let other = await EventHubTests.attempt { () throws(ToolError) in
            try await PersonBlocking.check(try! UserId("@carol:example.org"), on: AccessWorld.aliceKey, ignored: ignored)
        }
        let error = try #require(blocked.failure)

        // Assert
        #expect(error.code == "person_blocked")
        #expect(error.retryable == false)
        #expect(error.resultBody.content.first.map { block in
            if case .text(let text) = block { return text.hasPrefix("person_blocked: ") }
            return false
        } == true)
        #expect(error.readFault(era: .modern).code == .refused)
        #expect(other.failure == nil)
    }

    /// Media handles (4.8): an `m1.` handle opens to the event, file, approval and expiry it sealed for its own client
    /// and account only; another client's tokens, another account's (with the same keys or its own), a tampered handle
    /// and the same reference sealed as another token kind are all `cursor_invalid`. The handle never carries the file's
    /// source or key: its plaintext is the reference alone.
    @Test func mediaHandlesAreBoundToTheirClientAndAccount() async throws {
        // Arrange
        let keys = try await FixedKeys().keys(for: AccessWorld.aliceKey)
        let mine = AccessTokens(client: AccessWorld.client, account: AccessWorld.aliceKey, keys: keys)
        let otherClient = AccessTokens(client: ClientKey(sha256Digest: Array(repeating: 8, count: 32)), account: AccessWorld.aliceKey, keys: keys)
        let otherAccountSameKeys = AccessTokens(client: AccessWorld.client, account: AccessWorld.aliceWorkKey, keys: keys)
        let otherAccount = AccessTokens(
            client: AccessWorld.client, account: AccessWorld.aliceWorkKey, keys: try await FixedKeys().keys(for: AccessWorld.aliceWorkKey))
        let thumbnail = MediaReference(event: try EventId("$photo:example.org"), file: .thumbnail, approval: 3, epoch: [1, 2, 3, 4, 5, 6, 7, 8], expires: .seconds(3_600))
        let main = MediaReference(event: try EventId("$file:example.org"), file: .main, approval: 3, epoch: [1, 2, 3, 4, 5, 6, 7, 8], expires: .seconds(7_200))
        let handle = try MediaHandle.seal(thumbnail, tokens: mine)
        let mainHandle = try MediaHandle.seal(main, tokens: mine)
        var tampered = Array(handle)
        let middle = tampered.count / 2
        tampered[middle] = tampered[middle] == "A" ? "B" : "A"
        let asEventCursor = try mine.seal(thumbnail, for: .eventCursor).text

        // Act
        let opened = try MediaHandle.open(handle, tokens: mine)
        let openedMain = try MediaHandle.open(mainHandle, tokens: mine)
        let refusals = [
            Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(handle, tokens: otherClient) },
            Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(handle, tokens: otherAccountSameKeys) },
            Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(handle, tokens: otherAccount) },
            Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(String(tampered), tokens: mine) },
            Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(asEventCursor, tokens: mine) },
        ]

        // Assert
        #expect(handle.hasPrefix("m1."))
        #expect(opened == thumbnail)
        #expect(openedMain == main)
        #expect(refusals == Array(repeating: "cursor_invalid", count: 5))
        #expect(Set(String(decoding: thumbnail.jsonValue().encoded(), as: UTF8.self).split(separator: "\"").map(String.init)).isDisjoint(with: ["url", "key", "file_url"]))
    }

    /// A media handle works for the approval and the agent start it was issued in, for an hour: the same grant reads
    /// it a second before the hour ends; at the hour, under the grant's next generation (approved again, narrowed or
    /// changed) or in another agent start it is `cursor_expired`, so a link outlives neither the approval nor the hour.
    @Test func mediaHandlesEndWithTheirApprovalTheirAgentStartAndTheirHour() async throws {
        // Arrange
        let world = CommandWorld()
        let keys = try await FixedKeys().keys(for: AccessWorld.aliceKey)
        let tokens = AccessTokens(client: AccessWorld.client, account: AccessWorld.aliceKey, keys: keys)
        let clock = MediaHandleClock(epoch: AgentStartEpoch(time: world.time.timeSource), time: world.time.timeSource)
        let restarted = MediaHandleClock(epoch: AgentStartEpoch(time: world.time.timeSource), time: world.time.timeSource)
        let grant = Self.aliceGrant
        let changed = AccessGrant(
            client: grant.client, account: grant.account, user: grant.user, scope: grant.scope, consentedClasses: grant.consentedClasses,
            generation: grant.generation + 1)
        let event = try EventId("$photo:example.org")
        let handle = try MediaHandle.issue(event, file: .main, grant: grant, tokens: tokens, clock: clock)

        // Act
        await world.time.advance(by: .seconds(3_599))
        let withinTheHour = try MediaHandle.open(handle, tokens: tokens, grant: grant, clock: clock)
        let otherApproval = Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(handle, tokens: tokens, grant: changed, clock: clock) }
        let otherStart = Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(handle, tokens: tokens, grant: grant, clock: restarted) }
        await world.time.advance(by: .seconds(1))
        let atTheHour = Self.refusal { () throws(ToolError) in _ = try MediaHandle.open(handle, tokens: tokens, grant: grant, clock: clock) }

        // Assert
        #expect(withinTheHour.event == event)
        #expect(withinTheHour.file == .main)
        #expect(otherApproval == "cursor_expired")
        #expect(otherStart == "cursor_expired")
        #expect(atTheHour == "cursor_expired")
        await world.finish()
    }

    /// A result's `resource_link` blocks (5.10): one per `uri` of a `media` object, in order, named "Attachment" and never
    /// by the file's own name; a media URI anywhere else (in a message's text, or a `uri` outside `media`) is no link.
    @Test func resultsLinkEachMediaURIOnce() {
        // Arrange
        let structured: JSONValue = [
            "messages": [
                ["id": "$a:example.org", "text": "see fabric://media/m1.fake", "media": ["uri": "fabric://media/m1.one", "name": "secret plans.pdf"]],
                ["id": "$b:example.org", "uri": "fabric://media/m1.elsewhere"],
                ["id": "$c:example.org", "media": ["name": "no link.txt"]],
                ["id": "$d:example.org", "media": ["uri": "fabric://media/m1.two"]],
            ]
        ]

        // Act
        let links = MediaLinks.of(structured)

        // Assert
        #expect(links == ["fabric://media/m1.one", "fabric://media/m1.two"])
        #expect(MediaLinks.name == "Attachment")
    }

    /// The code of the error `body` throws, or `nil` when it returns.
    private static func refusal(_ body: () throws(ToolError) -> Void) -> String? {
        do {
            try body()
            return nil
        } catch {
            return error.code
        }
    }
}

/// Grants the test switches: unapproved until set.
final class SwitchableGrants: GrantDirectory {
    /// The approved test client's standing.
    private let standing = Mutex<ClientStanding?>(nil)

    /// Sets the test client's standing.
    func set(_ new: ClientStanding) {
        standing.withLock { $0 = new }
    }

    /// The test client's standing, not approved until set.
    func standing(of principal: PeerMeasurement) async -> ClientStanding {
        standing.withLock { $0 } ?? .notApproved(AccessWorld.client)
    }
}

/// Changes a feed delivered, in order.
final class ReceivedChanges: Sendable {
    /// The changes.
    private let changes = Mutex<[ServerChange]>([])

    /// Appends one.
    func append(_ change: ServerChange) {
        changes.withLock { $0.append(change) }
    }

    /// Every change so far.
    var all: [ServerChange] {
        changes.withLock { $0 }
    }
}
