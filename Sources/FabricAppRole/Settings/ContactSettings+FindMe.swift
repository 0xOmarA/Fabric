internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricRuntime
internal import os

/// Whether the account's identity server finds the account by its addresses (DESIGN 3.24.2): each listed address is
/// looked up with the hashed scheme, passively (`IdentityInteraction.passive`): only with a token Fabric already holds
/// for the chosen server, never registering, never asking for terms and never showing a sheet, so opening Settings
/// sends nothing to an identity server the account has not used from this Mac.
extension ContactSettings {
    /// Looks the listed addresses up at the chosen identity server; every address is `unknown` when the lookup cannot
    /// run on those terms or fails, and nothing is kept while "Let people find me" is not offered. A lookup whose answer
    /// lands after a later one's landed (opening Settings, then the read-back after an unbind) is dropped, so the boxes
    /// never go back to an older answer.
    package func readFindable() async {
        let number = findableReads.begin()
        guard case .offered = findMe, case .loaded(let list) = contacts else {
            publishFindable([:])
            return
        }
        let addresses = list.compactMap { contact in Self.lookupAddress(of: contact).map { (contact.address, $0) } }
        let lookup: IdentityLookup
        do throws(AccountIdentityUnavailable) {
            lookup = try await parts.identity.lookup()
        } catch {
            publishFindable(Dictionary(addresses.map { ($0.0, .unknown) }, uniquingKeysWith: { first, _ in first }), of: number)
            return
        }
        let answer: [String: FindMeLookup]
        do throws(IdentityLookupFailure) {
            let found = try await lookup.lookUp(addresses.map(\.1), interaction: .passive, trace: TraceID.random())
            let user = parts.user
            answer = Dictionary(
                addresses.map { ($0.0, found.user(for: $0.1) == user ? FindMeLookup.found : .notFound) }, uniquingKeysWith: { first, _ in first })
        } catch {
            Log.ui.notice("the find-me lookup did not run: \(cases: error)")
            answer = Dictionary(addresses.map { ($0.0, .unknown) }, uniquingKeysWith: { first, _ in first })
        }
        await findableRead()
        publishFindable(answer, of: number)
    }

    /// The lookup address of a listed contact: an email address, or a phone number in international form.
    static func lookupAddress(of contact: AccountContact) -> ThreePidAddress? {
        switch contact.medium {
        case .email: try? ThreePidAddress(email: contact.address)
        case .msisdn: try? ThreePidAddress(phone: contact.address)
        case .unknown: nil
        }
    }

    /// Publishes `next`, the answer of lookup `number` (none named: not a lookup's answer), when it differs and no
    /// later lookup's answer landed first.
    private func publishFindable(_ next: [String: FindMeLookup], of number: Int? = nil) {
        guard number.map({ findableReads.admits($0) }) ?? true, next != findable else {
            return
        }
        findable = next
        changed()
    }
}

/// Whether the identity server finds the account by one address.
nonisolated package enum FindMeLookup: Sendable, Equatable {
    /// It finds the account.
    case found
    /// It finds nobody, or someone else.
    case notFound
    /// Not looked up (no token held, terms missing, the lookup failed).
    case unknown
}
