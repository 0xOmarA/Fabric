import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricSync
import Foundation
import Testing

/// What Settings offers of the account's email and phone (R095, DESIGN 3.24.1): adding and removing follow
/// `m.3pid_changes` on a legacy server and the account page on OAuth; "Let people find me" is offered only while an
/// identity server is chosen (or the user is to be asked), never under None, never when `m.3pid_changes` is disabled
/// (on OAuth too), and a guest is offered neither.
struct ContactOffersTests {
    /// Every row of the table.
    @Test(arguments: ContactOfferCase.table)
    func findMeFollowsTheIdentityServerChoiceAndThreePidChanges(_ example: ContactOfferCase) throws {
        // Arrange
        let policy = try example.server.policy()

        // Act
        let offers = ContactOffers(policy: policy, access: example.access, selection: example.selection)

        // Assert
        #expect(offers.changes == example.changes)
        #expect(offers.findMe == example.findMe)
    }
}

/// One account of `findMeFollowsTheIdentityServerChoiceAndThreePidChanges`.
struct ContactOfferCase: Sendable, CustomTestStringConvertible {
    /// The account's server.
    enum Server: Sendable {
        /// A legacy v1.16 server whose `m.3pid_changes` is absent (nil) or this flag.
        case legacy(Bool?)
        /// An OAuth server with an account page that lists `org.matrix.profile`, whose `m.3pid_changes` is this flag.
        case oauth(Bool?)

        /// The policy of the server's facts.
        func policy() throws -> AccountManagementPolicy {
            let flag: Bool?
            let metadata: Knowledge<AuthServerMetadata>
            switch self {
            case .legacy(let value):
                flag = value
                metadata = .confirmedAbsent
            case .oauth(let value):
                flag = value
                metadata = .known(
                    AuthServerMetadata(
                        issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
                        tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: "https://auth.example.org/account",
                        accountManagementActionsSupported: [.profile]))
            }
            let capabilities = ServerCapabilities(threePidChanges: flag.map { BooleanCapability(enabled: $0) })
            return AccountManagementPolicy(
                versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(capabilities), authMetadata: metadata)
        }
    }

    /// The case's name.
    let name: String
    /// The server.
    let server: Server
    /// The account's access.
    let access: AccountAccess
    /// The identity server choice; none when it cannot be read.
    let selection: IdentityServerSelection?
    /// The expected add and remove offer.
    let changes: AccountActionOffer
    /// The expected find-me offer.
    let findMe: FindMeOffer

    /// The name.
    var testDescription: String { name }

    /// The identity server of the table.
    private static let vector: IdentityServerURL = {
        do {
            return try IdentityServerURL(validating: "https://vector.example.org")
        } catch {
            preconditionFailure("the table's identity server is valid")
        }
    }()

    /// The OAuth page's profile link.
    private static var profile: AccountActionOffer {
        guard let url = URL(string: "https://auth.example.org/account?action=org.matrix.profile") else {
            return .unknown
        }
        return .accountPage(url)
    }

    /// Every case.
    static let table: [ContactOfferCase] = [
        ContactOfferCase(
            name: "legacy, a chosen server", server: .legacy(nil), access: .member, selection: .server(vector), changes: .native, findMe: .offered(vector)),
        ContactOfferCase(name: "legacy, not chosen yet", server: .legacy(true), access: .member, selection: .unanswered, changes: .native, findMe: .askWhenNeeded),
        ContactOfferCase(name: "legacy, None", server: .legacy(nil), access: .member, selection: .disabled, changes: .native, findMe: .noIdentityServer),
        ContactOfferCase(
            name: "legacy, 3pid changes disabled", server: .legacy(false), access: .member, selection: .server(vector),
            changes: .notOffered(.capability(.threePidChanges)), findMe: .notOffered(.capability(.threePidChanges))),
        ContactOfferCase(name: "OAuth, a chosen server", server: .oauth(nil), access: .member, selection: .server(vector), changes: profile, findMe: .offered(vector)),
        ContactOfferCase(
            name: "OAuth, 3pid changes disabled", server: .oauth(false), access: .member, selection: .server(vector), changes: profile,
            findMe: .notOffered(.capability(.threePidChanges))),
        ContactOfferCase(name: "account data not read", server: .legacy(nil), access: .member, selection: nil, changes: .native, findMe: .unknown),
        ContactOfferCase(name: "guest", server: .legacy(nil), access: .guest, selection: .server(vector), changes: .needsFullAccount, findMe: .needsFullAccount),
    ]
}
