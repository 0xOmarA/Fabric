package import FabricCore
package import FabricJSON
import FabricCrypto

/// The client app a connection belongs to, measured by Fabric from the kernel, never declared by the client (agent
/// access 3.5). Only Developer ID and Apple-distributed code is named by its signer; any other code, team-signed or
/// not, is treated as unsigned, since any program can obtain such a team ID.
package enum ClientCode: Sendable, Hashable, JSONCodable {
    /// Signed with a Developer ID Application certificate or distributed through the Mac App Store, checked against
    /// `anchor apple generic` and the Developer ID Application or Mac App Store leaf marker: Apple vouches for the
    /// team, so an approval survives updates.
    case signed(team: TeamIdentifier, identifier: SigningIdentifier)
    /// An Apple platform binary (`/usr/bin/python3`, `osascript`): keyed by its signing identifier, so an approval
    /// survives OS updates.
    case platform(identifier: SigningIdentifier)
    /// Everything else (unsigned, ad-hoc, Apple Development, a Personal Team, a self-made identity): an approval
    /// holds only for this exact code at this path.
    case unstable(cdhash: CodeDirectoryHash, path: ExecutablePath)

    /// The canonical JSON form the client key is computed over.
    package func jsonValue() -> JSONValue {
        switch self {
        case .signed(let team, let identifier):
            ["kind": "signed", "team": .string(team.rawValue), "identifier": .string(identifier.rawValue)]
        case .platform(let identifier):
            ["kind": "platform", "identifier": .string(identifier.rawValue)]
        case .unstable(let cdhash, let path):
            ["kind": "unstable", "cdhash": .string(cdhash.hex), "path": .string(path.rawValue)]
        }
    }

    /// Decodes the stored form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "kind") {
        case "signed":
            self = .signed(
                team: TeamIdentifier(try json.decode(String.self, at: "team")),
                identifier: SigningIdentifier(try json.decode(String.self, at: "identifier")))
        case "platform":
            self = .platform(identifier: SigningIdentifier(try json.decode(String.self, at: "identifier")))
        case "unstable":
            guard let cdhash = CodeDirectoryHash(hex: try json.decode(String.self, at: "cdhash")) else {
                throw JSONDecodingError(.unrecognized)
            }
            self = .unstable(cdhash: cdhash, path: ExecutablePath(try json.decode(String.self, at: "path")))
        default:
            throw JSONDecodingError(.unrecognized)
        }
    }

    /// The client key: the first 16 bytes of SHA-256 over the canonical JSON (agent access 3.5).
    package var key: ClientKey {
        let canonical = (try? CanonicalJSON.encode(jsonValue())) ?? jsonValue().encoded()
        return ClientKey(sha256Digest: SHA256Digest.hash(canonical))
    }
}

/// A code-signing team identifier (`TESTTEAM01`), as the signature states it.
package struct TeamIdentifier: Sendable, Hashable {
    /// The identifier.
    package let rawValue: String

    /// Wraps an identifier.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// A code-signing identifier (`com.anthropic.claudefordesktop`, `com.apple.python3`).
package struct SigningIdentifier: Sendable, Hashable {
    /// The identifier.
    package let rawValue: String

    /// Wraps an identifier.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// A code directory hash (20 bytes for SHA-1 directories, 20 leading bytes of SHA-256 ones).
package struct CodeDirectoryHash: Sendable, Hashable {
    /// The hash bytes.
    package let bytes: [UInt8]

    /// Wraps hash bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Reads lower-case or upper-case hex; `nil` for anything else.
    package init?(hex: String) {
        guard let bytes = Hexadecimal.decode(hex, allowingUppercase: true), !bytes.isEmpty else { return nil }
        self.bytes = bytes
    }

    /// Lower-case hex.
    package var hex: String { Hexadecimal.encode(bytes) }
}

/// The main executable path of measured code.
package struct ExecutablePath: Sendable, Hashable {
    /// The absolute path.
    package let rawValue: String

    /// Wraps a path.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The last path component.
    package var fileName: String {
        String(rawValue.split(separator: "/").last ?? "")
    }
}
