import FabricAPI
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import Synchronization
import Testing

/// `DirectoryReads` (agent access 2.4, 6.2) over a process's episodes as `ProcessAccess` hands them out: every read
/// takes the newest episode's request sender when it starts, a read started while no episode runs (`serving(.onDemand)`
/// before the call's demand started one) waits for the sender of the episode that starts, and each read runs under its
/// own deadline on the injected clock, 8 seconds for a lookup and 20 for a search, answering the retryable
/// `waiting_for_owner` while it waits for an owner (no episode yet, or a rejected token the owner has not refreshed)
/// and `server_unreachable` naming the server when the server never answered.
@Suite
struct DirectoryReadsTests {
    /// A `DirectoryReads` made while one episode ran reads through the next episode's sender once that one replaced it,
    /// so a body that holds its reads across an episode switch never reaches the old episode's server.
    @Test func eachReadGoesThroughTheNewestEpisodesSender() async throws {
        // Arrange
        let world = EpisodeReadsWorld()
        let first = world.server(answering: "Alice First")
        let second = world.server(answering: "Alice Second")
        await world.episodes.switchTo(first.sender(time: world.time.timeSource))
        let reads = world.reads()

        // Act
        let before = try await reads.profile(of: EpisodeReadsWorld.alice)
        await world.episodes.switchTo(second.sender(time: world.time.timeSource))
        let after = try await reads.profile(of: EpisodeReadsWorld.alice)

        // Assert
        #expect(before == .found(UserText("Alice First")))
        #expect(after == .found(UserText("Alice Second")))
        #expect(first.count(matching: EpisodeReadsWorld.profile) == 1)
        #expect(second.count(matching: EpisodeReadsWorld.profile) == 1)
    }

    /// In `serving(.onDemand)` no episode runs until the call's demand starts one: a read started then waits, sending
    /// nothing, and answers through the sender of the episode its demand starts; one whose deadline passes first answers
    /// the retryable `waiting_for_owner` at exactly 8 seconds.
    @Test func readWaitsForTheSenderOfTheEpisodeItsDemandStarts() async throws {
        // Arrange
        let world = EpisodeReadsWorld()
        let server = world.server(answering: "Alice")
        let reads = world.reads()

        // Act
        let demanded = world.start { () async throws(ToolError) in try await reads.profile(of: EpisodeReadsWorld.alice) }
        await world.time.settle()
        let answeredBeforeTheEpisode = demanded.answer
        let sentBeforeTheEpisode = server.count(matching: EpisodeReadsWorld.profile)
        await world.episodes.switchTo(server.sender(time: world.time.timeSource))
        await world.time.settle()
        let answeredByTheEpisode = demanded.answer
        await world.episodes.episodeEnded()
        let unanswered = world.start { () async throws(ToolError) in try await reads.profile(of: EpisodeReadsWorld.alice) }
        await world.time.settle()
        await world.time.advance(by: DirectoryReads.lookupDeadline - .milliseconds(1))
        let answeredJustBeforeTheDeadline = unanswered.answer
        await world.time.advance(by: .milliseconds(1))

        // Assert
        #expect(answeredBeforeTheEpisode == nil)
        #expect(sentBeforeTheEpisode == 0)
        #expect(answeredByTheEpisode == .success(.found(UserText("Alice"))))
        #expect(server.count(matching: EpisodeReadsWorld.profile) == 1)
        #expect(answeredJustBeforeTheDeadline == nil)
        #expect(unanswered.answer == .failure(.waitingForOwner))
    }

    /// A read whose request waits for the owner's refresh of a token the server rejected (a non-owner never refreshes)
    /// answers the retryable `waiting_for_owner` when its deadline passes on the injected clock, 8 seconds for a lookup
    /// and 20 for a search, and not a moment before; a read whose server never answers, with no token waiting for the
    /// owner, answers `server_unreachable` naming the server at the same deadline.
    @Test(arguments: EpisodeRead.allCases)
    func deadlineAnswersWaitingForOwnerWhileTheReadWaitsForTheOwnersRefresh(read: EpisodeRead) async throws {
        // Arrange
        let world = EpisodeReadsWorld()
        let server = world.server(answering: "Alice")
        server.hold(read.pattern(.get))
        server.hold(read.pattern(.post))
        await world.episodes.switchTo(server.sender(time: world.time.timeSource))
        await world.episodes.setAwaitingTheOwnersRefresh(true)
        let reads = world.reads()

        // Act
        let waiting = world.start { () async throws(ToolError) in try await read.run(on: reads) }
        await world.time.settle()
        await world.time.advance(by: read.deadline - .milliseconds(1))
        let answeredJustBeforeTheDeadline = waiting.answer
        await world.time.advance(by: .milliseconds(1))
        await world.episodes.setAwaitingTheOwnersRefresh(false)
        let unreachable = world.start { () async throws(ToolError) in try await read.run(on: reads) }
        await world.time.settle()
        await world.time.advance(by: read.deadline)

        // Assert
        #expect(answeredJustBeforeTheDeadline == nil)
        #expect(waiting.answer == .failure(.waitingForOwner))
        #expect(unreachable.answer == .failure(.serverUnreachable(EpisodeReadsWorld.alice.server)))
        #expect(server.parked.isEmpty)
    }
}

/// One directory read of each deadline class.
enum EpisodeRead: CaseIterable, Sendable, CustomTestStringConvertible {
    /// A profile lookup (`GET /profile/{userId}`), under the 8-second bound.
    case profile
    /// A public room directory search (`/publicRooms`), under the 20-second bound.
    case publicRooms

    /// The read's bound.
    var deadline: Duration {
        switch self {
        case .profile: .seconds(8)
        case .publicRooms: .seconds(20)
        }
    }

    /// The requests the read makes with `method`.
    func pattern(_ method: HTTPMethod) -> RequestPattern {
        switch self {
        case .profile: RequestPattern(method, pathPrefix: "/_matrix/client/v3/profile/")
        case .publicRooms: RequestPattern(method, pathPrefix: "/_matrix/client/v3/publicRooms")
        }
    }

    /// Runs the read through `reads`; true once it answered.
    func run(on reads: DirectoryReads) async throws(ToolError) -> Bool {
        switch self {
        case .profile: _ = try await reads.profile(of: EpisodeReadsWorld.alice)
        case .publicRooms: _ = try await reads.publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 20, since: nil))
        }
        return true
    }

    /// The read's name.
    var testDescription: String {
        switch self {
        case .profile: "a lookup"
        case .publicRooms: "a search"
        }
    }
}

/// Alice's account over the episodes of one process, every clock and server on one manual time source.
struct EpisodeReadsWorld {
    /// Alice.
    static let alice = try! UserId("@alice:fabric.test")
    /// Alice's account.
    static let account = try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    /// Every profile request.
    static let profile = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/")

    /// The clocks.
    let time = ManualTimeSource()
    /// The episodes.
    let episodes = EpisodeSenders()

    /// A homeserver whose every profile names alice `name`.
    func server(answering name: String) -> MemoryHomeserver {
        let server = MemoryHomeserver(time: time)
        server.answerAlways(Self.profile, with: .response(.ok(["displayname": .string(name)])))
        return server
    }

    /// Alice's directory reads through the episodes.
    func reads() -> DirectoryReads {
        DirectoryReads(account: Self.account, user: Self.alice, device: try! DeviceId("ALICEDEV"), source: episodes, time: time.timeSource, reach: .anyServer, rooms: .everyRoom)
    }

    /// Runs `read` as a tracked task of the world's activity and keeps its answer; the test settles the clocks before it
    /// moves them, so the read's deadline is registered from the instant the read started.
    func start<Value: Sendable & Equatable>(_ read: @escaping @Sendable () async throws(ToolError) -> Value) -> StartedEpisodeRead<Value> {
        let started = StartedEpisodeRead<Value>()
        time.activity.root("test.directoryRead") {
            do throws(ToolError) {
                started.record(.success(try await read()))
            } catch {
                started.record(.failure(error))
            }
        }
        return started
    }
}

/// A read's answer once it ended.
final class StartedEpisodeRead<Value: Sendable & Equatable>: Sendable {
    /// The answer.
    private let ended = Mutex<Result<Value, ToolError>?>(nil)

    /// The answer, `nil` while the read runs.
    var answer: Result<Value, ToolError>? {
        ended.withLock { $0 }
    }

    /// Keeps `answer`.
    func record(_ answer: Result<Value, ToolError>) {
        ended.withLock { $0 = answer }
    }
}

/// A process's episodes as `ProcessAccess` hands them to directory reads: the newest episode's sender, waited for while
/// none runs (a tracked wait), and whether a read waits for an owner (none runs, or the test says a rejected token waits
/// for the owner's refresh).
actor EpisodeSenders: DirectorySource {
    /// The running episode's sender.
    private var sender: (any RequestSender)?
    /// Whether a rejected token of the running episode waits for the owner's refresh.
    private var awaitingRefresh = false
    /// Woken at every switch.
    private let switched = WakeSignal()

    /// An episode with `sender` replaces the running one.
    func switchTo(_ sender: any RequestSender) {
        self.sender = sender
        switched.notify()
    }

    /// The running episode ended.
    func episodeEnded() {
        sender = nil
        switched.notify()
    }

    /// Whether a rejected token waits for the owner's refresh.
    func setAwaitingTheOwnersRefresh(_ awaiting: Bool) {
        awaitingRefresh = awaiting
    }

    /// The running episode's sender, waiting for one.
    func requestSender(for account: AccountKey) async -> SenderLookup {
        while !Task.isCancelled {
            let generation = switched.generation
            if let sender {
                return .sender(sender)
            }
            await switched.wait(since: generation)
        }
        return .cancelled
    }

    /// No episode runs, or a rejected token waits for the owner.
    func awaitsOwner(of account: AccountKey) async -> Bool {
        sender == nil || awaitingRefresh
    }

    /// No store: these reads never open one.
    func readers(for account: AccountKey) async -> ReaderLookup {
        .unavailable
    }
}
