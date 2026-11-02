import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The guest's typed name under the account policy (EI 1.36, owner decision 15): a guest's token cannot read
/// `/capabilities` (`guest_access.md` does not list it), so the policy applies the specification's defaults for a
/// guest and asks the server for nothing the module does not list; the name queued at creation is set.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct GuestNamePolicyIntegrationTests {
    /// A guest named "Ada" on the sheet: the owner sends the queued `edge.profileEdit`, tuwunel's profile then says
    /// "Ada", and no request the guest module does not list (no `GET /capabilities`) reached the proxy.
    @Test func guestTypedNameIsSetWithoutAskingForCapabilities() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }

            // Act
            let signIn = await scenario.continueAsGuestOnTheSheet(name: "Ada")
            let account = try #require(signIn.account, "\(signIn.end)")
            let owner = try await scenario.acquired(account, in: runtime)
            let end = await Self.nameEditEnd(in: owner)
            let row = try await scenario.row(of: account)
            await runtime.quit(.terminating)
            await running.value
            let name = try await Self.displayName(of: row.userId, in: scenario)
            let capabilityReads = try await scenario.proxy.log().filter { $0.path == "/_matrix/client/v3/capabilities" }
            let forbidden = try await scenario.proxy.counters().guestForbidden

            // Assert
            #expect(end == .succeeded)
            #expect(name == "Ada")
            #expect(capabilityReads.isEmpty)
            #expect(forbidden == 0)
        }
    }

    /// How the store's `edge.profileEdit` intent ended, read at every commit of the owner's feed: succeeded once its
    /// row is gone (a succeeded row is deleted), failed with the reason its row keeps.
    static func nameEditEnd(in owner: AccountRuntime) async -> NameEditEnd? {
        let readers = owner.readers
        return await CommitWait.until(feed: owner.feed) { () async -> NameEditEnd? in
            do {
                return try await readers.read { snapshot throws(StoreFailure) -> NameEditEnd? in
                    guard let raw = try snapshot.query(NameEditQuery.ids, NoBindings()).first, let id = try? IntentID(bytes: raw) else {
                        return .succeeded
                    }
                    guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot), header.state == .failed else {
                        return nil
                    }
                    return .failed(header.terminalReason)
                }.value
            } catch {
                return .unreadable
            }
        }
    }

    /// The display name tuwunel's profile shows for `user`, read without a token.
    static func displayName(of user: UserId, in scenario: GuestScenario) async throws -> String? {
        let path = "/_matrix/client/v3/profile/\(AccountPolicyRun.encoded(user.rawValue))/displayname"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: nil)
        guard response.status == 200 else {
            return nil
        }
        return try response.document().root.decode(String.self, at: "displayname")
    }
}

/// How the guest's name edit ended.
enum NameEditEnd: Sendable, Equatable {
    /// It succeeded.
    case succeeded
    /// It failed for this reason.
    case failed(ReasonColumn<TerminalReason>)
    /// The store could not be read.
    case unreadable
}

/// The IDs of the store's profile-edit intents.
private enum NameEditQuery: StoreQuery {
    /// Every such intent.
    case ids

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = 'edge.profileEdit' ORDER BY created_commit" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
