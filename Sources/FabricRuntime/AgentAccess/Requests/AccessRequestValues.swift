package import FabricAccount
package import FabricCore
internal import FabricJSON
internal import FabricStore

/// A request code the user matches between the client's message and Fabric (agent access 4.4 step 2): three letters or
/// digits, a hyphen and three more, from an alphabet without look-alikes (no 0, O, 1, I, L).
package struct RequestCode: Sendable, Hashable {
    /// The alphabet: 31 characters.
    static let alphabet = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

    /// The code's text, `K7Q-42F`.
    package let text: String

    /// A code of `text`; anything but three alphabet characters, a hyphen and three more is refused.
    package init?(_ text: String) {
        let characters = Array(text)
        guard characters.count == 7, characters[3] == "-",
            characters.enumerated().allSatisfy({ $0.offset == 3 || Self.alphabet.contains($0.element) })
        else {
            return nil
        }
        self.text = text
    }

    /// A fresh random code.
    package static func random() -> RequestCode {
        let bytes = RuntimeRandom.sixteenBytes()
        let letters = bytes.prefix(6).map { alphabet[Int($0) % alphabet.count] }
        return RequestCode(checked: String(letters.prefix(3)) + "-" + String(letters.suffix(3)))
    }

    /// Wraps text known to be a code.
    private init(checked text: String) {
        self.text = text
    }
}

/// What the agent measured for one request (agent access 4.3, 4.4): the fields one MAC per registered account covers,
/// so neither the identity the sheet shows nor the "Calls itself" line can be edited on a genuine row.
package struct AccessRequestFields: Sendable, Hashable {
    /// The measured identity: code, host kind, display name and icon path.
    package let identity: ClientIdentity
    /// The signer's team name read from the Developer ID certificate, when measured.
    package let teamName: String?
    /// The `clientInfo` name the client declared, for display only.
    package let declaredName: String?
    /// The request code.
    package let code: RequestCode
    /// SHA-256 of the newest request notice's activation token (4.4 step 4), 32 bytes.
    package let activationHash: [UInt8]

    /// Fields from their parts.
    package init(identity: ClientIdentity, teamName: String?, declaredName: String?, code: RequestCode, activationHash: [UInt8]) {
        self.identity = identity
        self.teamName = teamName
        self.declaredName = declaredName
        self.code = code
        self.activationHash = activationHash
    }

    /// The canonical message each account's request key authenticates: every field, length-prefixed so no field can
    /// borrow another's bytes, an absent field written as `-`.
    package var message: [UInt8] {
        let code = (try? CanonicalJSON.encode(identity.code.jsonValue())) ?? identity.code.jsonValue().encoded()
        let parts: [String?] = [
            String(decoding: code, as: UTF8.self), identity.kind.rawValue, identity.displayName, teamName, identity.iconPath, declaredName, self.code.text,
            Hexadecimal.encode(activationHash),
        ]
        let encoded = parts.map { part in part.map { "\($0.utf8.count):\($0)" } ?? "-" }
        return Array(("fabric.agentAccess.request|" + encoded.joined(separator: "|")).utf8)
    }

    /// The MACs of these fields under each of `accounts`' request keys; an account whose key cannot be read is left
    /// out (its Allow is then not offered).
    package func macs(under accounts: [AccessKeyring]) -> [AccountKey: AccessMAC] {
        let message = message
        var macs: [AccountKey: AccessMAC] = [:]
        for keys in accounts {
            if let mac = try? keys.mac(.request, over: message) {
                macs[keys.account] = mac
            }
        }
        return macs
    }
}

/// One `access_request` row as stored, with its MACs (agent access 4.3).
package struct StoredAccessRequest: Sendable, Hashable {
    /// The fields.
    package let fields: AccessRequestFields
    /// One MAC per account that signed it.
    package let macs: [AccountKey: AccessMAC]

    /// A row.
    package init(fields: AccessRequestFields, macs: [AccountKey: AccessMAC]) {
        self.fields = fields
        self.macs = macs
    }

    /// The accounts of `accounts` whose MAC on this row verifies.
    package func verifiedAccounts(among accounts: [AccessKeyring]) -> Set<AccountKey> {
        let message = fields.message
        var verified: Set<AccountKey> = []
        for keys in accounts {
            if let mac = macs[keys.account], (try? keys.verifies(mac, .request, over: message)) == true {
                verified.insert(keys.account)
            }
        }
        return verified
    }
}

/// A request row whose MAC verified for at least one account (agent access 4.3): the only value `AccessGrantWriter`
/// approves or denies, built only by `AccessRequestReader`.
package struct VerifiedAccessRequest: Sendable, Hashable {
    /// The identity, computed from the verified row (the key from its code, never a key column).
    package let identity: ClientIdentity
    /// The signer's team name.
    package let teamName: String?
    /// The declared name, for "Calls itself".
    package let declaredName: String?
    /// The request code.
    package let code: RequestCode
    /// The accounts whose MAC verified: the only ones Allow may grant.
    package let verifiedAccounts: Set<AccountKey>
    /// SHA-256 of the current notice's activation token, which the sheet's opener checks (4.4 step 4).
    package let activationHash: [UInt8]

    /// A verified request, from the reader only.
    init(_ row: StoredAccessRequest, verified: Set<AccountKey>) {
        identity = row.fields.identity
        teamName = row.fields.teamName
        declaredName = row.fields.declaredName
        code = row.fields.code
        verifiedAccounts = verified
        activationHash = row.fields.activationHash
    }
}

/// A request as the app lists it (agent access 4.3, 4.4 step 7).
package enum AccessRequestListing: Sendable, Hashable {
    /// A row whose MAC verified for at least one account.
    case verified(VerifiedAccessRequest)
    /// "Damaged request": no MAC verifies; shown with the generic icon and no name, and never approvable. Don't Allow
    /// and Remove still work, by its client key.
    case damaged(ClientKey)
}

/// The app's reader of `access_request` (agent access 4.3): computes each client's key from the row's code, never from a
/// key column, and offers Allow for an account only where the row's MAC for that account verifies.
package enum AccessRequestReader {
    /// The listing of `rows` under the registered accounts' keys.
    package static func listing(of rows: [StoredAccessRequest], accounts: [AccessKeyring]) -> [AccessRequestListing] {
        rows.map { row in
            let verified = row.verifiedAccounts(among: accounts)
            guard !verified.isEmpty else {
                return .damaged(row.fields.identity.key)
            }
            return .verified(VerifiedAccessRequest(row, verified: verified))
        }
    }

    /// Where a click on `settings/agents?request=<code>` opens (4.4 step 4): the approval sheet only when the URL carries
    /// the activation token whose SHA-256 is the verified row's (each notice the agent posts replaces it), else the
    /// Agents pane with that request selected, since any local process can open an `x-fabric-open:` URL. A damaged
    /// row, an unknown code and a URL without a token never open the sheet.
    package static func activation(of code: RequestCode, token: ActivationToken?, in listing: [AccessRequestListing]) -> RequestActivation {
        for entry in listing {
            guard case .verified(let request) = entry, request.code == code else {
                continue
            }
            guard let token, token.matches(request.activationHash) else {
                return .selectRequest(code)
            }
            return .approvalSheet(request)
        }
        return .selectRequest(code)
    }

    /// The rows the agent keeps when `added` accounts join (4.3, "A MAC is never added to content the agent did not
    /// measure"): every row is MAC'd anew under every account in `accounts` only when it is one this process measured
    /// (rewritten from `measured`, never from the file) or its MAC verifies under one of `previous`; every other row is
    /// left out, which deletes it.
    package static func resigned(
        _ rows: [StoredAccessRequest], measured: [ClientKey: AccessRequestFields], previous: [AccessKeyring], accounts: [AccessKeyring]
    ) -> [StoredAccessRequest] {
        rows.compactMap { row in
            let key = row.fields.identity.key
            if let fields = measured[key] {
                return StoredAccessRequest(fields: fields, macs: fields.macs(under: accounts))
            }
            guard !row.verifiedAccounts(among: previous).isEmpty else {
                return nil
            }
            return StoredAccessRequest(fields: row.fields, macs: row.fields.macs(under: accounts))
        }
    }
}

/// What a request URL opens (agent access 4.4 step 4).
package enum RequestActivation: Sendable, Hashable {
    /// The approval sheet of this verified request: the URL carried its current activation token.
    case approvalSheet(VerifiedAccessRequest)
    /// Settings > Agents with the request of this code selected; the user opens the sheet with Review….
    case selectRequest(RequestCode)
}
