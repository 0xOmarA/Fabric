package import FabricAPI
internal import FabricAccount
package import FabricCore
internal import FabricJSON

/// Hashed lookups of addresses at the account's identity server (identity-service-api.md "Association lookup"; EI 1.37):
/// "Prior to performing a lookup clients SHOULD make a request to the `/hash_details` endpoint", then `POST /lookup`
/// with the pepper it gave.
///
/// SHA-256 is used whenever `/hash_details` offers it. A server offering only `none` gets clear-text queries only once
/// the user agreed for this account and server (the shared "Send Addresses Without Hashing?" sheet records it through
/// `IdentitySession.recordUnhashedConsent(at:)`); until then the lookup sends nothing more and says so. An
/// `M_INVALID_PEPPER` (the server rotated it) reads `/hash_details` again once and repeats the lookup once ("being
/// careful to avoid retry loops"). Each answer is mapped back to the address the caller gave.
///
/// ```swift
/// let found = try await IdentityLookup(session: runtime.identity).lookUp([alice], interaction: .user(sheet), trace: .random())
/// ```
package struct IdentityLookup: Sendable {
    /// The account's identity session.
    private let session: IdentitySession

    /// Lookups through `session`.
    package init(session: IdentitySession) {
        self.session = session
    }

    /// The Matrix users `addresses` are bound to at the selected identity server.
    package func lookUp(_ addresses: [ThreePidAddress], interaction: IdentityInteraction, trace: TraceID) async throws(IdentityLookupFailure)
        -> IdentityLookupResult
    {
        let server: IdentityServerURL
        do {
            server = try await session.credentials(interaction: interaction, trace: trace).server
        } catch {
            throw .identity(error)
        }
        var repeated = false
        while true {
            let plan = try await plan(of: addresses, at: server, interaction: interaction, trace: trace)
            let request = IdentityLookupUsersV2Request(algorithm: plan.algorithm.rawValue, pepper: plan.pepper, addresses: Array(plan.queries.keys).sorted())
            do {
                let answer = try await session.send(IdentityLookupUsersV2(request: request), interaction: interaction, trace: trace)
                return IdentityLookupResult(server: server, mappings: answer.mappings, queries: plan.queries)
            } catch .network(.rejected(.invalidPepper, _)) where !repeated {
                repeated = true
            } catch {
                throw .identity(error)
            }
        }
    }

    /// The algorithm, pepper and queries of a lookup of `addresses` at `server`, after `/hash_details`.
    private func plan(of addresses: [ThreePidAddress], at server: IdentityServerURL, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityLookupFailure) -> LookupPlan
    {
        let details: IdentityGetHashDetailsResponse
        do {
            details = try await session.send(IdentityGetHashDetails(), interaction: interaction, trace: trace)
        } catch {
            throw .identity(error)
        }
        let algorithm: IdentityLookupAlgorithm
        switch IdentityLookupAlgorithm.choice(offered: details.algorithms) {
        case .hashed:
            algorithm = .sha256
        case .unhashedOnly:
            let consent: UnhashedLookupConsent
            do {
                consent = try await session.unhashedConsent(at: server)
            } catch {
                throw .identity(error)
            }
            guard case .given = consent else {
                throw .unhashedNeedsConsent(server)
            }
            algorithm = .none
        case .unsupported:
            throw .noSupportedAlgorithm(details.algorithms)
        }
        return LookupPlan(algorithm: algorithm, pepper: details.lookupPepper, addresses: addresses)
    }
}

/// One lookup's algorithm, pepper and the address each query stands for.
private struct LookupPlan: Sendable {
    /// The algorithm.
    let algorithm: IdentityLookupAlgorithm
    /// The pepper `/hash_details` gave.
    let pepper: String
    /// The address of each query string.
    let queries: [String: ThreePidAddress]

    /// The plan of `addresses` under `algorithm` and `pepper`.
    init(algorithm: IdentityLookupAlgorithm, pepper: String, addresses: [ThreePidAddress]) {
        self.algorithm = algorithm
        self.pepper = pepper
        queries = Dictionary(addresses.map { (IdentityLookupHashing.query($0, algorithm: algorithm, pepper: pepper), $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// What a lookup found: the user each address is bound to, if any.
package struct IdentityLookupResult: Sendable, Equatable {
    /// The identity server that answered.
    package let server: IdentityServerURL
    /// The users found, by address; an address without a binding is absent.
    package let users: [ThreePidAddress: UserId]

    /// The result of `mappings` (query to user ID text) under `queries`; a query the server answered that Fabric did not
    /// ask, or a value that is not a user ID, is left out.
    init(server: IdentityServerURL, mappings: JSONMap<String>, queries: [String: ThreePidAddress]) {
        self.server = server
        var users: [ThreePidAddress: UserId] = [:]
        for (query, text) in mappings.entries {
            guard let address = queries[query.rawValue], let user = try? UserId(text) else {
                continue
            }
            users[address] = user
        }
        self.users = users
    }

    /// The user `address` is bound to, `nil` when none.
    package func user(for address: ThreePidAddress) -> UserId? {
        users[address]
    }
}

/// Why a lookup gave no result.
package enum IdentityLookupFailure: Error, Sendable, Equatable {
    /// The identity session refused or its request failed.
    case identity(IdentityAccessFailure)
    /// The server offers only clear-text lookups and the user has not agreed for it: the shared sheet asks, and its
    /// Continue records the consent (Cancel sends nothing).
    case unhashedNeedsConsent(IdentityServerURL)
    /// `/hash_details` offers no algorithm Fabric supports.
    case noSupportedAlgorithm([String])
}
