import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-T5 and the recording presenter: persisted payloads and codes never decode as a default (backbone 5.2), an
/// unreadable payload costs one row and never the lane, and the shared notification center keeps every field and
/// every unknown problem code verbatim across processes (PN 4.4).
@Suite(.scratchDirectory, .scenarioAudit)
struct PersistedPresentationTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// A pending row whose sealed payload carries an unknown text case is rejected `presenterRejected` while the
    /// next row is added; a presented row with an unknown state code reads as `corruptRow`; and the agent's
    /// permission code reads no default for an unknown value.
    @Test func persistedPayloadsRoundTripUnknownCases() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$future", from: Self.bob, "future"), .text("$known", from: Self.bob, "known")])
        let future = try await fixture.identifier(of: try EventId("$future"), in: Self.room)
        let known = try await fixture.identifier(of: try EventId("$known"), in: Self.room)
        let request = try #require(try await fixture.presented().first { $0.row.identifier == future }?.request)
        let text = String(decoding: request.jsonValue().encoded(), as: UTF8.self).replacingOccurrences(of: "[\"message\"", with: "[\"futureText\"")
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            let sealed = try txn.seal(Array(text.utf8), column: PresentedPayload.column, rowKey: Array(future.rawValue.utf8))
            try txn.execute(PayloadOverwrite.set, Parameters(future.rawValue, sealed), effect: .bookkeeping)
        }

        // Act
        let outcome = try await fixture.reconciler.pass()
        let futureRow = try await fixture.row(future)
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(StateOverwrite.unknown, known.rawValue, effect: .bookkeeping)
        }
        let corrupt = await #expect(throws: StoreFailure.self) { try await fixture.presented() }

        // Assert
        #expect(outcome.added.map(\.identifier) == [known])
        #expect(futureRow?.state == .rejected)
        #expect(futureRow?.reason == .presenterRejected)
        #expect(corrupt.map { failure in if case .corruptRow = failure { true } else { false } } == true)
        #expect(PresenterAuthorization(rawValue: 9) == nil)
        #expect(PresenterAuthorization.allCases.map { PresenterAuthorization(rawValue: $0.rawValue) } == PresenterAuthorization.allCases)
        await fixture.release()
    }

    /// Two centers over one journal file, as two processes of the bundle: one role's add is listed and removed by the
    /// other, the permission one sets is the one the other reads, and every field of a request (subtitle, activation
    /// URL, a health tag with a problem code this build does not know) reads back verbatim.
    @Test func sharedFileCenterGivesBothRolesOneListAndOnePermission() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "center").appending(path: "notification-center.jsonl")
        let app = RecordingPresenter(center: SharedNotificationCenter(file: file), build: BuildStamp(bytes: [1, 2]), label: "app")
        let agentCenter = SharedNotificationCenter(file: file)
        let agent = RecordingPresenter(center: agentCenter, build: BuildStamp(bytes: [1, 2]), label: "agent")
        let identifier = try NotificationIdentifier("fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.7.42.0")
        let destination = NotificationDestination(
            account: PosterFixture.account, target: .event(room: try RoomNid(7), event: try EventNid(42), threadRoot: try EventNid(40)))
        let message = PresenterRequest(
            identifier: identifier, threadIdentifier: "fab1.0123456789abcdef0123456789abcdef.g.7.40", category: .message,
            content: RenderedNotificationText(title: "Room", subtitle: "Bob", body: "Hi \"there\"\n"), sound: .standard, interruption: .active,
            activation: ActivationURL(.notification(destination)), relevance: .twoMemberRoom, marker: .plain)
        let tag = HealthNoticeTag(scope: .agent, problem: try HealthProblemCode("someFutureProblem.v2"))
        let notice = PresenterRequest(
            identifier: try NotificationIdentifier.health(.agent), threadIdentifier: "fab1.h.group", category: .health,
            content: RenderedNotificationText(title: "Fabric", subtitle: nil, body: "paused"), sound: .none, interruption: .passive,
            activation: ActivationURL(.healthFix(.agent)), relevance: .other, marker: .healthNotice(tag))

        // Act
        try await app.add(message)
        try await app.add(notice)
        let listed = try await agent.delivered()
        await agent.remove([identifier])
        try agentCenter.setAuthorization(.denied)
        let permission = await app.authorization()
        let state = try SharedNotificationCenter(file: file).state()

        // Assert
        #expect(listed.map(\.identifier) == [identifier, notice.identifier])
        #expect(listed.last?.marker == .healthNotice(tag))
        #expect(state.adds.map(\.request) == [message, notice])
        #expect(state.adds.map(\.presenter) == ["app", "app"])
        #expect(state.removals == [identifier])
        #expect(state.delivered.map(\.request) == [notice])
        #expect(permission == .denied)
    }
}

/// Replaces a presented row's sealed payload.
enum PayloadOverwrite: StoreStatement {
    /// The update.
    case set

    /// Identifier, payload.
    typealias Bindings = Parameters<String, SealedBlob>

    /// The SQL.
    var sql: StaticString { "UPDATE notify_presented SET payload = ?2 WHERE identifier = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes a state code no build knows.
enum StateOverwrite: StoreStatement {
    /// The update.
    case unknown

    /// Identifier.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE notify_presented SET state = 9, payload = NULL WHERE identifier = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
