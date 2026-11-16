package import FabricAPI
package import FabricCore
internal import FabricJSON

/// What the server logout after the local wipe needs once the store is gone (EI 1.6, 1.11): the homeserver and
/// the tokens of the session to end, kept in the Keychain item `<bundle id>.logout` between `savingServerLogout`
/// and `serverLogout`.
///
/// The value is a secret (it carries the tokens), so it travels only as `SecretBytes` and this file, which turns
/// tokens into item bytes and back, is on the reveal allowlist (lint L5). Nothing else of the account survives
/// the wipe: the journal reads this item, sends one request and deletes it.
///
/// ```swift
/// let record = PendingLogoutRecord(homeserver: row.homeserver, session: .legacy(token))
/// try await custodian.maintainer.savePendingLogout(record, for: account)
/// ```
package struct PendingLogoutRecord: Sendable, Equatable, CustomReflectable {
    /// The homeserver the session belongs to.
    package let homeserver: HomeserverURL
    /// The session to end and how.
    package let session: EndableSession
    /// The identity servers' tokens the account held, logged out best effort with the session (EI 1.37).
    package let identity: [IdentityLogoutTarget]

    /// A record of `session` at `homeserver`, and of the identity tokens `identity`.
    package init(homeserver: HomeserverURL, session: EndableSession, identity: [IdentityLogoutTarget] = []) {
        self.homeserver = homeserver
        self.session = session
        self.identity = identity
    }

    /// The `pending_server_logout.auth_api` code of the session.
    package var authAPI: AuthAPI {
        switch session {
        case .legacy: .legacy
        case .oauth: .oauth
        }
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An identity server token the server logout also ends (`POST /_matrix/identity/v2/account/logout`), best effort.
package struct IdentityLogoutTarget: Sendable, Equatable {
    /// The identity server.
    package let server: IdentityServerURL
    /// Its token.
    package let token: IdentityAccessToken

    /// The token `token` at `server`.
    package init(server: IdentityServerURL, token: IdentityAccessToken) {
        self.server = server
        self.token = token
    }
}

/// A session as the server logout ends it (EI 1.11 `serverLogout`).
package enum EndableSession: Sendable, Equatable {
    /// A legacy session: `POST /logout` with its access token. Its refresh token, when the server issued one, renews an
    /// access token that expired before the logout went out (a sign-out made offline for longer than the token's life,
    /// or of a session the server soft-logged-out), so the session can still be ended.
    case legacy(AccessToken, refresh: RefreshTokenGrant = .notIssued)
    /// An OAuth session: its tokens are revoked at the session's revocation endpoint (RFC 7009, MSC4254), or,
    /// when its metadata declared none, ended with `POST /logout`.
    case oauth(OAuthEnding)
}

extension EndableSession {
    /// The session of `tokens`, ended with `api`, the API that issued them: the legacy access token, or the OAuth
    /// pair with the session persisted at sign-in (sign-in's discards, which hold a session no store recorded).
    package init(api: CredentialAPI, tokens: IssuedTokens) {
        switch api {
        case .legacy: self = .legacy(tokens.access, refresh: tokens.refresh)
        case .oauth(let session): self = .oauth(OAuthEnding(session: session, access: tokens.access, refresh: tokens.refresh))
        }
    }
}

/// The OAuth half of an endable session.
package struct OAuthEnding: Sendable, Equatable {
    /// The session persisted at sign-in: the client ID and the revocation endpoint.
    package let session: OAuthSession
    /// The access token.
    package let access: AccessToken
    /// The refresh token, when the server issued one.
    package let refresh: RefreshTokenGrant

    /// An ending of `session` with its tokens.
    package init(session: OAuthSession, access: AccessToken, refresh: RefreshTokenGrant) {
        self.session = session
        self.access = access
        self.refresh = refresh
    }
}

/// The value layout of the pending-logout item: versioned JSON, so a later build can add members.
///
/// `{"v": 1, "homeserver": text, "api": "legacy" | "oauth", "access": token, "refresh": token?, "session": {...}?,
/// "identity": [{"server": text, "token": token}]?}`. A value of another version or shape is `malformed` and is never sent
/// anywhere; `identity`, added within version 1, is absent in items of earlier builds, which then end no identity
/// token, and an entry of it that does not read is left out, never sent. A legacy item's `refresh`, also added within
/// version 1, is absent in items of earlier builds (their session then cannot be renewed), and an earlier build reading
/// an item of this one ignores it and ends the session as it always did.
enum PendingLogoutItemCodec {
    /// The layout version this build writes and reads.
    static let version: Int64 = 1

    /// The item bytes of `record`.
    static func encode(_ record: PendingLogoutRecord) -> SecretBytes {
        var object = JSONObject(members: [
            JSONObject.Member(key: "v", value: .number(JSONNumber(version))),
            JSONObject.Member(key: "homeserver", value: .string(record.homeserver.baseText)),
        ])
        switch record.session {
        case .legacy(let access, let refresh):
            object["api"] = "legacy"
            object["access"] = .string(access.revealForAuthorizationHeader())
            if case .issued(let refresh) = refresh {
                object["refresh"] = .string(refresh.revealForTokenRequest())
            }
        case .oauth(let ending):
            object["api"] = "oauth"
            object["access"] = .string(ending.access.revealForAuthorizationHeader())
            object["session"] = ending.session.jsonValue()
            if case .issued(let refresh) = ending.refresh {
                object["refresh"] = .string(refresh.revealForTokenRequest())
            }
        }
        if !record.identity.isEmpty {
            object["identity"] = .array(
                record.identity.map { target in
                    ["server": .string(target.server.baseText), "token": .string(target.token.revealForAuthorizationHeader())]
                })
        }
        return SecretBytes(JSONValue.object(object).encoded())
    }

    /// The record an item's bytes hold, or why they hold none.
    ///
    /// Every layout failure, whatever its cause, is `malformed`: the journal deletes such an item rather than send
    /// anything built from it.
    static func decode(_ value: SecretBytes) -> PendingLogoutDecoding {
        value.withSecretBytes { bytes -> PendingLogoutDecoding in
            do throws(PendingLogoutLayoutError) {
                return .decoded(try record(of: try document(of: bytes).root))
            } catch {
                return .malformed
            }
        }
    }

    /// The parsed document of an item's bytes.
    private static func document(of bytes: [UInt8]) throws(PendingLogoutLayoutError) -> JSONDocument {
        do {
            return try JSONDocument.parse(bytes)
        } catch {
            throw .unparsable(error)
        }
    }

    /// The record of a parsed value.
    private static func record(of json: JSONView) throws(PendingLogoutLayoutError) -> PendingLogoutRecord {
        guard try member(Int64.self, at: "v", of: json) == version else {
            throw .unknownVersion
        }
        let homeserver = try homeserver(try member(String.self, at: "homeserver", of: json))
        let access = AccessToken(try member(String.self, at: "access", of: json))
        let identity = identityTargets(in: json)
        let refresh = RefreshTokenGrant(try optionalMember(String.self, at: "refresh", of: json).map(RefreshToken.init))
        switch try member(String.self, at: "api", of: json) {
        case "legacy":
            return PendingLogoutRecord(homeserver: homeserver, session: .legacy(access, refresh: refresh), identity: identity)
        case "oauth":
            let session = try member(OAuthSession.self, at: "session", of: json)
            let ending = OAuthEnding(session: session, access: access, refresh: refresh)
            return PendingLogoutRecord(homeserver: homeserver, session: .oauth(ending), identity: identity)
        default:
            throw .unknownAPI
        }
    }

    /// The identity tokens an item lists; an entry without an `https` server or a token is left out.
    private static func identityTargets(in json: JSONView) -> [IdentityLogoutTarget] {
        guard let list = json["identity"], let entries = try? list.elements() else {
            return []
        }
        return entries.compactMap { entry in
            guard let text = try? entry.decode(String.self, at: "server"), let server = try? IdentityServerURL(validating: text),
                let token = try? entry.decode(String.self, at: "token")
            else {
                return nil
            }
            return IdentityLogoutTarget(server: server, token: IdentityAccessToken(token))
        }
    }

    /// The homeserver the item names, validated as sign-in validated it.
    private static func homeserver(_ text: String) throws(PendingLogoutLayoutError) -> HomeserverURL {
        do {
            return try HomeserverURL(validating: text)
        } catch {
            throw .invalidHomeserver(error)
        }
    }

    /// The required member `key` of `json` as `T`.
    private static func member<T: JSONDecodable>(
        _ type: T.Type,
        at key: JSONKey,
        of json: JSONView
    ) throws(PendingLogoutLayoutError) -> T {
        do {
            return try json.decode(type, at: key)
        } catch {
            throw .undecodable(error)
        }
    }

    /// The optional member `key` of `json` as `T`; `nil` when it is absent or null.
    private static func optionalMember<T: JSONDecodable>(
        _ type: T.Type,
        at key: JSONKey,
        of json: JSONView
    ) throws(PendingLogoutLayoutError) -> T? {
        do {
            return try json.decodeOptional(type, at: key)
        } catch {
            throw .undecodable(error)
        }
    }
}

/// What decoding an item's bytes found.
enum PendingLogoutDecoding: Sendable {
    /// A record of this build's layout.
    case decoded(PendingLogoutRecord)
    /// Bytes of another version or shape.
    case malformed
}

/// Why item bytes are not a record of this layout.
///
/// The codec throws it so each failure keeps its cause; `decode(_:)` folds every case into `malformed`, because
/// the journal's answer to an unreadable item is the same whatever made it unreadable.
private enum PendingLogoutLayoutError: Error, Sendable, Equatable {
    /// The bytes are not JSON.
    case unparsable(JSONParseError)
    /// A member is missing or of the wrong type.
    case undecodable(JSONDecodingError)
    /// The `homeserver` member is not a valid homeserver URL.
    case invalidHomeserver(HomeserverURLError)
    /// The `v` member names another version.
    case unknownVersion
    /// The `api` member names an API this build does not know.
    case unknownAPI
}
