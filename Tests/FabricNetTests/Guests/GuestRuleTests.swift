import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestServer
import Foundation
import Testing

/// The coordinator's guest rule (ES 1.3.7, 1.2.7; EI 1.36).
@Suite(.serialized)
struct GuestRuleTests {
    /// Generated over every operation of the catalog (each sent as a probe with that operation's metadata) and the
    /// profile operations of three fields: with a guest token, a listed operation goes with the token, an operation that
    /// needs no token or an optional-token read goes without `Authorization`, and every other one reaches no transport
    /// and ends `rejected(M_GUEST_ACCESS_FORBIDDEN)` with status 403; with a member token every operation that may carry
    /// one goes with it. `refresh` is left out: its admission waits for a path stable for 5 s, which this fixture never
    /// reports, and it needs no token, so a guest's goes like anyone's.
    @Test func guestTokenRequestsFollowTheModuleForEveryOperation() async throws {
        // Arrange
        let operations = EndpointCatalog.specEndpoints.filter { $0.operation != .refresh }
            .map { OperationMetadata(operation: $0.operation, method: $0.method, auth: $0.auth, effect: $0.effect) }
        let guest = try CoordinatorFixture(credentials: Self.credentials(.guest), responder: { _ in .emptyObject })
        let member = try CoordinatorFixture(credentials: Self.credentials(.member), responder: { _ in .emptyObject })

        // Act
        var guestOutcomes: [ProbeOutcome] = []
        var memberOutcomes: [ProbeOutcome] = []
        for metadata in operations {
            guestOutcomes.append(await Self.probe(metadata, through: guest))
            memberOutcomes.append(await Self.probe(metadata, through: member))
        }
        let fields = [
            await Self.profile(.setProfileField, field: "displayname", through: guest),
            await Self.profile(.setProfileField, field: "avatar_url", through: guest),
            await Self.profile(.deleteProfileField, field: "displayname", through: guest),
            await Self.profile(.deleteProfileField, field: "m.tz", through: guest),
        ]

        // Assert
        let listed = Set(GuestListedOperation.allCases.map(\.operation))
        for outcome in guestOutcomes where outcome.metadata.operation != .setProfileField && outcome.metadata.operation != .deleteProfileField {
            let metadata = outcome.metadata
            if listed.contains(metadata.operation) {
                #expect(outcome.result == .sent(.bearer(AccessToken("guest-token"))), "\(metadata.operation)")
            } else if metadata.auth == .none || (metadata.auth == .optionalToken && metadata.effect == .read) {
                #expect(outcome.result == .sent(.none), "\(metadata.operation)")
            } else {
                #expect(outcome.result == .refusedBeforeSending, "\(metadata.operation)")
            }
        }
        for outcome in memberOutcomes {
            let expected: ProbeResult = outcome.metadata.auth == .none ? .sent(.none) : .sent(.bearer(AccessToken("member-token")))
            #expect(outcome.result == expected, "\(outcome.metadata.operation)")
        }
        #expect(fields == [.sent(.bearer(AccessToken("guest-token"))), .refusedBeforeSending, .sent(.bearer(AccessToken("guest-token"))), .refusedBeforeSending])
    }

    /// Every guest-token request the rule refuses is counted in the census's `net.guestRefusals` tally under its
    /// operation, once per refusal, and a listed operation is not: two `createRoom` probes and one listed `sync` probe
    /// with a guest token leave `createRoom` with two runs and nothing else; with a member token nothing is counted.
    @Test func everyRefusedGuestRequestIsCountedByItsOperationAndNoSentOneIs() async throws {
        // Arrange
        let guest = try CoordinatorFixture(credentials: Self.credentials(.guest), responder: { _ in .emptyObject })
        let member = try CoordinatorFixture(credentials: Self.credentials(.member), responder: { _ in .emptyObject })
        let create = try #require(EndpointCatalog.specEndpoints.first { $0.operation == .createRoom })
        let sync = try #require(EndpointCatalog.specEndpoints.first { $0.operation == .sync })
        let probes = [create, create, sync].map { OperationMetadata(operation: $0.operation, method: $0.method, auth: $0.auth, effect: $0.effect) }
        let guestTally = guest.census.tally(CensusName("net.guestRefusals"))
        let memberTally = member.census.tally(CensusName("net.guestRefusals"))
        guestTally.start()
        memberTally.start()

        // Act
        var outcomes: [ProbeResult] = []
        for metadata in probes {
            outcomes.append(await Self.probe(metadata, through: guest).result)
            _ = await Self.probe(metadata, through: member)
        }
        let guestRuns = guestTally.stop().mapValues(\.runs)
        let memberRuns = memberTally.stop()

        // Assert
        #expect(outcomes == [.refusedBeforeSending, .refusedBeforeSending, .sent(.bearer(AccessToken("guest-token")))])
        #expect(guestRuns == [OperationID.createRoom.rawValue: 2])
        #expect(memberRuns.isEmpty)
    }

    /// Credentials holding one token of `access`.
    private static func credentials(_ access: TokenAccess) -> ScriptedCredentials {
        let credentials = ScriptedCredentials()
        credentials.set(.token(AccessToken(access == .guest ? "guest-token" : "member-token"), .initial, access))
        return credentials
    }

    /// Sends one probe of `metadata` and reports whether and how it reached the transport.
    private static func probe(_ metadata: OperationMetadata, through fixture: CoordinatorFixture) async -> ProbeOutcome {
        let before = fixture.transport.requests.count
        let result: Result<Void, NetworkFailure> = await ProbeEndpoint.$metadata.withValue(metadata) {
            do throws(NetworkFailure) {
                _ = try await fixture.coordinator.send(ProbeEndpoint(), scope: fixture.scope, options: fixture.options())
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        return ProbeOutcome(metadata: metadata, result: Self.result(of: result, fixture: fixture, before: before))
    }

    /// Sends a profile-field operation of `field`.
    private static func profile(_ operation: OperationID, field: String, through fixture: CoordinatorFixture) async -> ProbeResult {
        let before = fixture.transport.requests.count
        let user: UserId
        do {
            user = try UserId("@guest:fabric.test")
        } catch {
            return .refusedBeforeSending
        }
        let result: Result<Void, NetworkFailure>
        do throws(NetworkFailure) {
            switch operation {
            case .setProfileField:
                _ = try await fixture.coordinator.send(
                    SetProfileField(userId: user, keyName: field, content: JSONObject()), scope: fixture.scope, options: fixture.options())
            default:
                _ = try await fixture.coordinator.send(DeleteProfileField(userId: user, keyName: field), scope: fixture.scope, options: fixture.options())
            }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        return Self.result(of: result, fixture: fixture, before: before)
    }

    /// What one send did: a new transport request with its authorization, or the guest refusal without one.
    private static func result(of result: Result<Void, NetworkFailure>, fixture: CoordinatorFixture, before: Int) -> ProbeResult {
        let requests = fixture.transport.requests
        if requests.count > before, let last = requests.last {
            return .sent(last.authorization)
        }
        if case .failure(.rejected(.guestAccessForbidden, status: 403)) = result {
            return .refusedBeforeSending
        }
        return .otherwise(String(describing: result))
    }
}

/// The metadata of one operation of the catalog.
struct OperationMetadata: Sendable, Equatable {
    /// The operation.
    let operation: OperationID
    /// Its method.
    let method: HTTPMethod
    /// Its authentication.
    let auth: AuthRequirement
    /// Its effect.
    let effect: EffectClass
}

/// What one probe did.
private struct ProbeOutcome {
    /// The operation probed.
    let metadata: OperationMetadata
    /// What happened.
    let result: ProbeResult
}

/// Whether a probe reached the transport.
private enum ProbeResult: Equatable {
    /// It did, with this authorization.
    case sent(RequestAuthorization)
    /// It did not and failed with the guest refusal.
    case refusedBeforeSending
    /// Anything else.
    case otherwise(String)
}

/// An endpoint whose operation, method, authentication and effect are those of the task's probe: one value per
/// operation of the catalog, so the coordinator's rule is exercised over all of them without building each endpoint's
/// parameters.
struct ProbeEndpoint: Endpoint {
    /// The probe's metadata.
    @TaskLocal static var metadata = OperationMetadata(operation: .getVersions, method: .get, auth: .none, effect: .read)

    /// Nothing is decoded.
    typealias Response = Void
    /// The probe's operation.
    static var operation: OperationID { metadata.operation }
    /// The probe's method.
    static var method: HTTPMethod { metadata.method }
    /// The probe's authentication.
    static var auth: AuthRequirement { metadata.auth }
    /// The probe's effect.
    static var effect: EffectClass { metadata.effect }
    /// Any pool.
    static var rateClass: RateClass { .maintenance }
    /// A fixed path.
    var location: EndpointLocation { .path(EndpointPath(base: .clientV3, segments: [.literal("probe")])) }
    /// No query.
    var query: [QueryItem] { [] }
    /// No body.
    var body: RequestBody { .none }
    /// Ordinary deadlines.
    var timeout: TimeoutProfile { .standard }

    /// Nothing to decode.
    static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) {}
}
