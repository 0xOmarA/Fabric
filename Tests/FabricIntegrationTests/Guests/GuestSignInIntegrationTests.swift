import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// A guest is a stored account (owner decision 13; EI 1.36, 1.9): signed in through the production sign-in composition,
/// stored with access `guest`, its typed name queued in the creation transaction, owned by the production runtime.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(5)))
struct GuestSignInIntegrationTests {
    /// Headless through the production composition's sign-in model on tuwunel with guests allowed (behind `guest_strict`):
    /// after discovery `SignInOptions.guest` is true, `continueAsGuest(name: "Ada")` ends `signedIn`, the registry row and
    /// the credentials say guest, the store already holds the queued `edge.profileEdit` intent (`set` of `displayname`
    /// "Ada") when `signedIn` is published (so a kill before the owner runs cannot lose the name), the guest's owner sends
    /// it and tuwunel's profile then returns "Ada" with no request the module does not list, and the account is owned
    /// again after a relaunch.
    @Test func guestSignInCreatesAStoredGuestAccount() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let runtime = try scenario.processRuntime()
            let first = Task { await runtime.run() }
            let signIn = try await scenario.continueAsGuest(name: "Ada")
            let account = try #require(signIn.account, "\(signIn.end)")
            let row = try await scenario.row(of: account)
            let stored = try await GuestStore.read(account, in: scenario)

            // Act
            _ = try await scenario.owner(of: account, in: runtime)
            let name = try await eventuallyFinds("tuwunel's profile shows the typed name", timeout: .seconds(30)) {
                try await GuestStore.displayName(of: row.userId, in: scenario).flatMap { $0 == "Ada" ? $0 : nil }
            }
            await runtime.quit(.terminating)
            await first.value
            let relaunched = try scenario.processRuntime()
            let second = Task { await relaunched.run() }
            let ownedAgain = try await scenario.owner(of: account, in: relaunched)
            await relaunched.quit(.terminating)
            await second.value
            let forbidden = try await scenario.proxy.counters().guestForbidden

            // Assert
            #expect(signIn.options?.guest == true)
            #expect(row.access == .guest)
            #expect(row.stage == .active)
            #expect(row.replaces == .original)
            #expect(stored.tokenAccess == TokenAccessCode.guest)
            #expect(stored.gateBasis == GateBasis.localEvidence.rawValue)
            #expect(stored.nameEdits == [ProfileEditOperation.set(field: "displayname", value: .string("Ada"))])
            #expect(name == "Ada")
            #expect(ownedAgain.account == account)
            #expect(forbidden == 0)
        }
    }

    /// With `/versions` rewritten to advertise only v1.1 the options offer no guest sign-in, `continueAsGuest` changes
    /// nothing and no `kind=guest` request is sent (the methods page's registration probe, `POST /register` without a
    /// `kind`, still goes out).
    @Test func guestSignInIsNotOfferedBelowVersionOnePointTwo() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            try await scenario.proxy.addRule(ProxyMatch(path: "^/_matrix/client/versions$"), .rewrite([.set(path: "versions", value: ["v1.1"])]))
            let mark = try await scenario.proxy.logMark()
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }

            // Act
            let signIn = try await scenario.continueAsGuest(name: "Ada")
            await runtime.quit(.terminating)
            await running.value
            let registrations = try await scenario.proxy.log(since: mark).filter {
                $0.path == "/_matrix/client/v3/register" && $0.query["kind"] == "guest"
            }
            let rows = try await scenario.registry.accounts()

            // Assert
            #expect(signIn.options?.guest == false)
            #expect(signIn.account == nil)
            #expect(Self.isChoosing(signIn.end), "\(signIn.end)")
            #expect(registrations.isEmpty)
            #expect(rows.isEmpty)
        }
    }

    /// Whether the sheet shows the methods.
    private static func isChoosing(_ state: SignInState) -> Bool {
        if case .choosing = state {
            return true
        }
        return false
    }
}

/// What a new guest store holds, read with the store's own key.
struct GuestStore: Sendable {
    /// `credentials.access`.
    let tokenAccess: Int64
    /// `identity_binding.gate_basis`.
    let gateBasis: Int64
    /// The payloads of the store's `edge.profileEdit` intents.
    let nameEdits: [ProfileEditOperation]

    /// Reads `account`'s store.
    static func read(_ account: AccountKey, in scenario: GuestScenario) async throws -> GuestStore {
        let readers = try scenario.readers(of: account)
        return try await readers.read { snapshot throws(StoreFailure) in
            let access = try snapshot.query(GuestColumnQuery.tokenAccess, NoBindings()).first ?? 0
            let basis = try snapshot.query(GuestColumnQuery.gateBasis, NoBindings()).first ?? 0
            let ids = try snapshot.query(ProfileEditIntentQuery.ids, NoBindings())
            var edits: [ProfileEditOperation] = []
            for raw in ids {
                guard let id = try? IntentID(bytes: raw),
                    case .found(let payload) = try IntentRecords.payload(of: id, as: AccountOperationKind<ProfileEditOperation>.self, in: snapshot)
                else {
                    continue
                }
                edits.append(payload.operation)
            }
            return GuestStore(tokenAccess: access, gateBasis: basis, nameEdits: edits)
        }.value
    }

    /// The display name tuwunel's profile shows for `user`, read as a member would.
    static func displayName(of user: UserId, in scenario: GuestScenario) async throws -> String? {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(user.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")/displayname"),
            as: nil)
        guard response.status == 200 else {
            return nil
        }
        return try response.document().root.decode(String.self, at: "displayname")
    }
}

/// One column of a guest store's account module.
private enum GuestColumnQuery: StoreQuery {
    /// `credentials.access`.
    case tokenAccess
    /// `identity_binding.gate_basis`.
    case gateBasis

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .tokenAccess: "SELECT access FROM credentials WHERE id = 1"
        case .gateBasis: "SELECT gate_basis FROM identity_binding WHERE id = 1"
        }
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// The IDs of the store's profile-edit intents.
private enum ProfileEditIntentQuery: StoreQuery {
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
