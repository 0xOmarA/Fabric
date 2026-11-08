package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricMCP
package import FabricStore
internal import Foundation

/// The keys agent access derives for one account (agent access 4.8, 6.3): each from the account's sealing key with
/// HKDF-SHA256 and its own `info`, so no key serves two purposes, the agent holds no new key, and tokens and command
/// identities survive restarts. `store` names the account store the tokens are bound to, so a cursor of a recreated
/// store is refused.
package struct AccountAccessKeys: Sendable {
    /// `fabric.agentAccess.token.v1`: page cursors and other sealed tokens.
    package let token: SecretBytes
    /// `fabric.agentAccess.command.v1`: command identities from request ids and line identities.
    package let command: SecretBytes
    /// `fabric.agentAccess.step.v1`: Fabric-side step bodies, step identities from request ids and step activation
    /// tokens (4.7, CR-W12-107).
    package let step: SecretBytes
    /// The account store's identity.
    package let store: StoreID

    /// Keys derived from `input`, the account's sealing key as the composition reads it, for the store `store`.
    package init(derivingFrom input: SecretBytes, store: StoreID) {
        token = HKDF.sha256(input: input, salt: .zero, info: Array("fabric.agentAccess.token.v1".utf8), length: .key)
        command = HKDF.sha256(input: input, salt: .zero, info: Array("fabric.agentAccess.command.v1".utf8), length: .key)
        step = HKDF.sha256(input: input, salt: .zero, info: Array("fabric.agentAccess.step.v1".utf8), length: .key)
        self.store = store
    }
}

/// Where the framework gets an account's keys (agent access 4.8). The agent's composition reads the account's sealing
/// key the way its store reads do (W12.7e); a locked Keychain is `account_unavailable(locked)`, never a dialog.
package protocol AccessKeySource: Sendable {
    /// The keys of `account`.
    func keys(for account: AccountKey) async throws(ToolError) -> AccountAccessKeys
}

/// A value a token carries (agent access 4.8): an engine continuation, a position, a step reference. Encoded as JSON
/// inside the sealed box, so the client sees only ciphertext.
package protocol TokenState: Sendable, JSONCodable {}

/// Seals and opens one client's tokens on one account (agent access 4.8). The associated data binds the client key,
/// the account, the use (the tool and the token's purpose) and the store identity, so a token of another client,
/// account, tool or store, or a tampered one, never opens: the caller answers `cursor_invalid`.
package struct AccessTokens: Sendable {
    /// The client.
    private let client: ClientKey
    /// The account.
    private let account: AccountKey
    /// The keys.
    private let keys: AccountAccessKeys

    /// The tokens of `client` on `account`.
    package init(client: ClientKey, account: AccountKey, keys: AccountAccessKeys) {
        self.client = client
        self.account = account
        self.keys = keys
    }

    /// Seals `state` for `use`.
    package func seal<State: TokenState>(_ state: State, for use: TokenUse) throws(ToolError) -> SealedToken {
        do {
            return try SealedToken.seal(Data(state.jsonValue().encoded()), keyBytes: keys.token, binding: binding(use), prefix: use.prefix)
        } catch {
            throw .internalFault(FaultReference.logged("a token could not be sealed"))
        }
    }

    /// Opens `text` as a token of `use`; anything that does not open, or opens to a value of another shape, is
    /// `cursor_invalid`.
    package func open<State: TokenState>(_ text: String, as type: State.Type, for use: TokenUse) throws(ToolError) -> State {
        guard let plaintext = try? SealedToken(text: text).open(keyBytes: keys.token, binding: binding(use), prefix: use.prefix),
            let document = try? JSONDocument.parse(plaintext), let state = try? State(json: document.root)
        else {
            throw .cursorInvalid
        }
        return state
    }

    /// The associated data: purpose, client, account, use and store, each length-free because every part is fixed
    /// width or ends at a separator no part contains.
    private func binding(_ use: TokenUse) -> Data {
        Data("fabric.agentAccess|\(use.label)|\(client.hex)|\(account.rawValue)|\(HexBytes.text(keys.store.bytes))".utf8)
    }
}

/// What a token is for (agent access 4.8): its prefix and the use its associated data names.
package enum TokenUse: Sendable, Hashable {
    /// A page cursor of a paged tool.
    case pageCursor(ToolName)
    /// A position a tool seals itself (`read_messages`' two cursors), named by the tool and its own purpose.
    case toolPosition(ToolName, purpose: StaticString)
    /// A confirmation token of the token fallback, which the model passes back as `confirmation` (4.7).
    case confirmationToken(ToolName)
    /// The MRTR `requestState` of a confirmation (4.7).
    case confirmationState(ToolName)
    /// The MRTR `requestState` of a Fabric-side step (4.7).
    case stepState(ToolName)
    /// One account's part of an event cursor (4.8, 8.5).
    case eventCursor
    /// A media handle (4.8, 9).
    case mediaHandle

    /// The prefix the client sees.
    var prefix: TokenPrefix {
        switch self {
        case .pageCursor, .toolPosition: .pageCursor
        case .confirmationToken, .confirmationState, .stepState: .state
        case .eventCursor: .eventCursor
        case .mediaHandle: .media
        }
    }

    /// The use's part of the associated data.
    var label: String {
        switch self {
        case .pageCursor(let tool): "page|\(tool.rawValue)"
        case .toolPosition(let tool, let purpose): "position|\(tool.rawValue)|\(purpose.description)"
        case .confirmationToken(let tool): "confirmation|\(tool.rawValue)"
        case .confirmationState(let tool): "confirmationState|\(tool.rawValue)"
        case .stepState(let tool): "stepState|\(tool.rawValue)"
        case .eventCursor: "events"
        case .mediaHandle: "media"
        }
    }

    /// Uses compare by their labels.
    package static func == (lhs: TokenUse, rhs: TokenUse) -> Bool {
        lhs.label == rhs.label
    }

    /// Uses hash by their labels.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(label)
    }
}

/// Lower-case hex, for the parts of associated data and keyed messages.
enum HexBytes {
    /// The hex text of `bytes`.
    static func text(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// The bytes of lower-case hex `text` (a position a token carries), `nil` when it is not even-length lower-case hex.
    static func bytes(of text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        var index = 0
        while index < digits.count {
            guard let high = value(of: digits[index]), let low = value(of: digits[index + 1]) else {
                return nil
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return bytes
    }

    /// One lower-case hex digit's value.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}
