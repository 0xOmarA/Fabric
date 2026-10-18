import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Actions a guest is not offered (ES 1.4.7, DC 9.10): submitted anyway through the production submitter, each ends
/// with its kind's typed failure and sends nothing, while commands on other lanes still run.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestRefusedActionsIntegrationTests {
    /// `AccountCapabilities` answers `needsFullAccount` for New Room, starting a direct chat, blocking people and asking
    /// to join; the matching commands (`sync.createRoom`, the `m.direct` and `m.ignored_user_list` edits, a knock)
    /// submitted anyway each end `failed` with `rejected(M_GUEST_ACCESS_FORBIDDEN)`, none of their requests is in the
    /// proxy's log, a typing start is dropped with no request and no failure, and a text message on another lane is
    /// sent (the proxy logs its `PUT /send`).
    @Test func everyActionAGuestIsNotOfferedEndsTypedWithoutARequest() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let run = try await GuestRun.start(scenario)
            let room = try await GuestRooms.joinOne(run, member: member)
            let elsewhere = try await GuestRooms.createRoom(as: member, in: scenario)
            let capabilities = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))
            let owner = try await scenario.owner(of: run.account, in: run.runtime)
            let mark = try await scenario.proxy.logMark()
            let direct = try KeyedDocumentEdit(.direct(.add(member.userID, room)))
            let ignore = try KeyedDocumentEdit(.ignoredUsers(.add(member.userID)))
            let refused: [Command] = [
                try Command(CreateRoomCommand(request: CreateRoomRequest(name: "Not for guests", preset: .privateChat)), lane: .independent, origin: .ui),
                try Command(EditSharedDocumentCommand(direct), lane: direct.lane, origin: .ui),
                try Command(EditSharedDocumentCommand(ignore), lane: ignore.lane, origin: .ui),
                try Command(MembershipCommand(room: elsewhere, action: .knock(via: [])), lane: .serial(.room(elsewhere)), origin: .ui),
            ]

            // Act
            let offered = [AccountAction.createRoom, .startDirectChat, .ignoreUser, .knock].map(capabilities.availability(of:))
            for command in refused {
                _ = try await owner.submitter.submit(command)
            }
            try await GuestPositions.submit(SetTypingCommand(room: room, typing: .typing), lane: room, run: run)
            try await GuestPositions.submit(try RecentEmojiRuntimeTests.text("still here", in: room), lane: room, run: run)
            let failures = try await GuestRefusals.waitForTerminal(count: refused.count, of: run)
            let sent = try await GuestRefusals.waitForSend(in: room, since: mark, scenario: scenario)
            let log = try await scenario.proxy.log(since: mark).filter { $0.accessToken == run.tokenText }
            await run.stop()

            // Assert
            #expect(offered.allSatisfy { $0 == .needsFullAccount })
            #expect(failures.count == refused.count)
            #expect(failures.allSatisfy { $0 == #"["rejected","M_GUEST_ACCESS_FORBIDDEN"]"# }, "\(failures)")
            #expect(sent)
            #expect(log.filter(GuestRefusals.isRefusedRequest).isEmpty, "\(log.filter(GuestRefusals.isRefusedRequest).map(\.path))")
        }
    }
}

/// The steps of the refused-actions scenario.
enum GuestRefusals {
    /// Whether a logged request belongs to an action a guest is not offered.
    static func isRefusedRequest(_ entry: ProxyLogEntry) -> Bool {
        entry.path.hasSuffix("/createRoom") || entry.path.contains("/account_data/") || entry.path.contains("/knock/")
            || entry.path.contains("/typing/")
    }

    /// Waits until `count` intents of the guest's store ended `failed` and returns their terminal reasons.
    static func waitForTerminal(count: Int, of run: GuestRun) async throws -> [String] {
        let readers = try run.scenario.readers(of: run.account)
        return try await eventuallyFinds("the refused commands ended", timeout: .seconds(60)) {
            let reasons = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(RefusalProbe.terminal, NoBindings()) }.value
            return reasons.count >= count ? reasons : nil
        }
    }

    /// Waits until the guest's `PUT /send` in `room` was answered 200.
    static func waitForSend(in room: RoomId, since mark: Int, scenario: GuestScenario) async throws -> Bool {
        let proxy = scenario.proxy
        return try await eventuallyFinds("the text message was sent", timeout: .seconds(60)) {
            let sends = try await proxy.log(since: mark).filter {
                $0.method == "PUT" && ($0.path.removingPercentEncoding ?? $0.path).contains("/rooms/\(room.rawValue)/send/m.room.message/")
                    && $0.status == 200
            }
            return sends.isEmpty ? nil : true
        }
    }
}

/// The terminal reasons of the store's failed intents.
private enum RefusalProbe: StoreQuery {
    /// Every failed intent's reason.
    case terminal

    /// No parameters.
    typealias Bindings = NoBindings
    /// The reason's JSON text.
    typealias Row = String

    /// The SQL: state 5 is `failed`.
    var sql: StaticString { "SELECT terminal_reason FROM intent WHERE state = 5 ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
