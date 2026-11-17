import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// Step 2's recording through the production sink (agent access 4.3, 4.4 steps 2 and 3, 12.1): each request is written
/// to `access_request` and noticed with `fab1.a.request` carrying its activation token, within the prompt caps: at
/// most 3 notices per client and 10 for every client in any 24 hours, of which at most 4 for unsigned clients.
@Suite(.scratchDirectory)
struct RequestNoticeTests {
    /// A request of `name`, signed or unsigned.
    private static func fields(_ name: String, unsigned: Bool = false) throws -> AccessRequestFields {
        let code: ClientCode =
            unsigned
            ? .unstable(cdhash: CodeDirectoryHash(bytes: Array(repeating: 0xAB, count: 20)), path: ExecutablePath("/Users/me/bin/\(name)"))
            : .signed(team: TeamIdentifier("TESTTEAM01"), identifier: SigningIdentifier("app.fabric.test.\(name)"))
        return AccessRequestFields(
            identity: ClientIdentity(code: code, kind: .commandLineAgent, displayName: name, iconPath: nil), teamName: nil, declaredName: nil,
            code: RequestCode("K7Q-42F")!, activationHash: Array(repeating: 9, count: 32))
    }

    /// Agent access off holds a request's notice back; on, or a preference that could not be read, notices it. Before,
    /// an unreadable preference counted as off and the request was never noticed, without a word.
    @Test func anUnreadablePreferenceStillNoticesARequest() {
        // Arrange
        let readings: [AgentAccessPreference?] = [.on, .off, nil]

        // Act
        let noticed = readings.map { NoticedRequests.notices(under: $0) }

        // Assert
        #expect(noticed == [true, false, true])
    }

    /// A sink over a fresh `agent.sqlite`, its notices recorded, on `time`, with agent access `on` or not.
    private static func sink(_ name: String, time: ManualTimeSource, on: Bool = true) async throws -> NoticeWorld {
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: name)), profile: .host)
        let notices = RecordedNotices()
        let requests = AgentStoreRequests(store: store) { [] }
        return NoticeWorld(store: store, notices: notices, sink: NoticedRequests(requests: requests, notices: notices, time: time.timeSource) { on })
    }

    /// Each request row written tells the app (`recorded`, which the composition turns into `agentStatusChanged`), also
    /// while agent access is off and no notice is posted, so an open Settings window counts the request at once (3.24).
    @Test func eachRecordedRequestTellsTheApp() async throws {
        // Arrange
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "told")), profile: .host)
        let notices = RecordedNotices()
        let told = Mutex(0)
        let sink = NoticedRequests(
            requests: AgentStoreRequests(store: store) { [] }, notices: notices, time: ManualTimeSource().timeSource,
            recorded: { told.withLock { $0 += 1 } }) { false }

        // Act
        await sink.record(try Self.fields("Claude Code"), activationToken: Array(repeating: 5, count: 16))
        await sink.record(try Self.fields("Codex"), activationToken: Array(repeating: 6, count: 16))
        let rows = try await store.accessRequests()

        // Assert
        #expect(rows.count == 2)
        #expect(told.withLock { $0 } == 2)
        #expect(notices.posted.isEmpty)
    }

    /// While agent access is off the request is written but no notice is posted (2.7).
    @Test func noNoticeWhileAgentAccessIsOff() async throws {
        // Arrange
        let world = try await Self.sink("off", time: ManualTimeSource(), on: false)

        // Act
        await world.sink.record(try Self.fields("Claude Code"), activationToken: Array(repeating: 5, count: 16))
        let rows = try await world.store.accessRequests()

        // Assert
        #expect(rows.count == 1)
        #expect(world.notices.posted.isEmpty)
    }

    /// A recorded request is written and noticed with the measured name, its code and the token whose hash the row keeps.
    @Test func recordedRequestIsWrittenAndNoticed() async throws {
        // Arrange
        let world = try await Self.sink("noticed", time: ManualTimeSource())
        let token = Array(repeating: UInt8(5), count: 16)

        // Act
        await world.sink.record(try Self.fields("Claude Code"), activationToken: token)
        let rows = try await world.store.accessRequests()

        // Assert
        #expect(rows.map(\.fields.identity.displayName) == ["Claude Code"])
        guard case .request(let notice)? = world.notices.posted.first else {
            Issue.record("no request notice")
            return
        }
        #expect(notice.requester == .named("Claude Code"))
        #expect(notice.code.text == "K7Q-42F")
        #expect(notice.token.bytes == token)
    }

    /// The fourth request of one client in a day is written but not noticed; a day later it is noticed again.
    @Test func oneClientGetsThreeNoticesADay() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await Self.sink("per-client", time: time)
        let token = Array(repeating: UInt8(5), count: 16)

        // Act
        for _ in 0..<4 {
            await world.sink.record(try Self.fields("Claude Code"), activationToken: token)
        }
        let sameDay = world.notices.posted.count
        await time.advance(by: .seconds(24 * 60 * 60))
        await world.sink.record(try Self.fields("Claude Code"), activationToken: token)

        // Assert
        #expect(sameDay == 3)
        #expect(world.notices.posted.count == 4)
    }

    /// Unsigned clients get at most 4 notices a day together, and every client 10 together.
    @Test func unsignedAndTotalCapsHold() async throws {
        // Arrange
        let world = try await Self.sink("caps", time: ManualTimeSource())
        let token = Array(repeating: UInt8(5), count: 16)

        // Act
        for index in 0..<6 {
            await world.sink.record(try Self.fields("tool\(index)", unsigned: true), activationToken: token)
        }
        let unsigned = world.notices.posted.count
        for index in 0..<10 {
            await world.sink.record(try Self.fields("app\(index)"), activationToken: token)
        }

        // Assert
        #expect(unsigned == 4)
        #expect(world.notices.posted.count == 10)
    }
}

/// A sink, its store and its notices.
private struct NoticeWorld {
    /// `agent.sqlite`.
    let store: AgentStatusStore
    /// The notices posted.
    let notices: RecordedNotices
    /// The sink.
    let sink: NoticedRequests
}

/// The notices posted, in order.
final class RecordedNotices: AgentAccessNotices {
    /// The notices.
    private let notices = Mutex<[AgentAccessNotice]>([])

    /// Records `notice`.
    func post(_ notice: AgentAccessNotice) async {
        notices.withLock { $0.append(notice) }
    }

    /// The notices posted.
    var posted: [AgentAccessNotice] {
        notices.withLock { $0 }
    }
}
