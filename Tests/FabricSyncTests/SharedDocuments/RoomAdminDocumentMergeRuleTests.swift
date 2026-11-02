import FabricCore
import FabricJSON
import FabricSync
import FabricWork
import Testing

/// DC 13.3's server ACL and canonical alias documents merged onto chosen latest copies (W12.2, W14.10; R041, R056,
/// R059): ACL lists de-duplicated by exact string, `allow_ip_literals` and unknown keys kept, and every result that
/// would shut out the account's own server refused, also when another admin narrowed the ACL meanwhile; addresses keep
/// unknown keys and the order of untouched alternatives and never name one alias twice.
struct RoomAdminDocumentMergeRuleTests {
    /// The room.
    static let room = try! RoomId("!room:example.org")
    /// The account's own server.
    static let own = try! ServerName("example.org")

    /// The keyed ACL edit of `patch` guarding the own server.
    static func acl(_ patch: ServerACLPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.serverACL(room, patch, ServerACLGuard(keeping: own)))
    }

    /// The keyed address edit of `patch`.
    static func address(_ patch: CanonicalAliasPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.canonicalAlias(room, patch))
    }

    /// A pattern.
    static func pattern(_ text: String) throws -> ACLPattern {
        try ACLPattern(text)
    }

    /// Removing a pattern drops every copy of it and keeps the other list, the flag and unknown keys; adding one already
    /// listed under another spelling only once de-duplicates the list by exact string.
    @Test func serverACLRemoveDropsEveryCopyAndAddDeduplicatesByExactString() throws {
        // Arrange
        let document: JSONObject = ["allow": ["*"], "deny": ["evil.org", "bad.org", "evil.org", "EVIL.org"], "allow_ip_literals": false, "x": 1]

        // Act
        let removed = SharedDocumentMerge.merge(try Self.acl(.remove(.deny, try Self.pattern("evil.org"))), onto: .present(document), policy: .waitForUser)
        let added = SharedDocumentMerge.merge(try Self.acl(.add(.deny, try Self.pattern("new.org"))), onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(removed == .write(.content(["allow": ["*"], "deny": ["bad.org", "EVIL.org"], "allow_ip_literals": false, "x": 1])))
        #expect(added == .write(.content(["allow": ["*"], "deny": ["evil.org", "bad.org", "EVIL.org", "new.org"], "allow_ip_literals": false, "x": 1])))
    }

    /// Setting `allow_ip_literals` keeps both lists and unknown keys as they are, and a room without an ACL starts from
    /// the open one.
    @Test func serverACLEditKeepsAllowIPLiteralsAndUnknownKeys() throws {
        // Arrange
        let document: JSONObject = ["allow": ["*.example.org", "example.org"], "deny": ["evil.org"], "org.example.note": "keep"]

        // Act
        let flagged = SharedDocumentMerge.merge(try Self.acl(.setAllowIPLiterals(false)), onto: .present(document), policy: .waitForUser)
        let fresh = SharedDocumentMerge.merge(try Self.acl(.add(.deny, try Self.pattern("evil.org"))), onto: .absent, policy: .waitForUser)

        // Assert
        #expect(
            flagged == .write(.content(["allow": ["*.example.org", "example.org"], "deny": ["evil.org"], "org.example.note": "keep", "allow_ip_literals": false])))
        #expect(fresh == .write(.content(["allow": ["*"], "allow_ip_literals": true, "deny": ["evil.org"]])))
    }

    /// A deny matching the own server, a removed last `allow` and an `allow` narrowed past the own server each fail their
    /// precondition with no write.
    @Test func editsThatShutOutTheOwnServerFail() throws {
        // Arrange
        let open: JSONObject = ["allow": ["*"], "deny": []]
        let listed: JSONObject = ["allow": ["example.org", "friend.org"], "deny": []]

        // Act
        let denyOwn = SharedDocumentMerge.merge(try Self.acl(.add(.deny, try Self.pattern("*.org"))), onto: .present(open), policy: .waitForUser)
        let lastAllow = SharedDocumentMerge.merge(try Self.acl(.remove(.allow, try Self.pattern("*"))), onto: .present(open), policy: .waitForUser)
        let narrowed = SharedDocumentMerge.merge(try Self.acl(.remove(.allow, try Self.pattern("example.org"))), onto: .present(listed), policy: .waitForUser)
        let kept = SharedDocumentMerge.merge(try Self.acl(.remove(.allow, try Self.pattern("friend.org"))), onto: .present(listed), policy: .waitForUser)

        // Assert
        #expect(denyOwn == .preconditionFailed(.present(open)))
        #expect(lastAllow == .preconditionFailed(.present(open)))
        #expect(narrowed == .preconditionFailed(.present(listed)))
        #expect(kept == .write(.content(["allow": ["example.org"], "deny": []])))
    }

    /// Another admin narrowed `allow` to exclude the own server after this deny was made: the deny rebases onto that
    /// copy and fails instead of writing an ACL that shuts the account out.
    @Test func concurrentForeignAllowChangeThatWouldLockUsOutFailsAtMerge() throws {
        // Arrange
        let edit = try Self.acl(.add(.deny, try Self.pattern("evil.org")))
        let before: JSONObject = ["allow": ["*"], "deny": []]
        let foreign: JSONObject = ["allow": ["friend.org"], "deny": []]

        // Act
        let onBefore = SharedDocumentMerge.merge(edit, onto: .present(before), policy: .waitForUser)
        let onForeign = SharedDocumentMerge.merge(edit, onto: .present(foreign), policy: .waitForUser)

        // Assert
        #expect(onBefore == .write(.content(["allow": ["*"], "deny": ["evil.org"]])))
        #expect(onForeign == .preconditionFailed(.present(foreign)))
    }

    /// Adding an alternative keeps the others in order and unknown keys, and adding the main address adds nothing.
    @Test func canonicalAliasAddAlternativeKeepsOthersAndUnknownKeys() throws {
        // Arrange
        let document: JSONObject = ["alias": "#main:example.org", "alt_aliases": ["#b:example.org", "#a:example.org"], "x": true]

        // Act
        let added = SharedDocumentMerge.merge(try Self.address(.addAlternative(try RoomAlias("#c:example.org"))), onto: .present(document), policy: .waitForUser)
        let main = SharedDocumentMerge.merge(try Self.address(.addAlternative(try RoomAlias("#main:example.org"))), onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(added == .write(.content(["alias": "#main:example.org", "alt_aliases": ["#b:example.org", "#a:example.org", "#c:example.org"], "x": true])))
        #expect(main == .alreadyApplied)
    }

    /// Making an alternative the main address removes it from the alternatives; clearing the main address removes only
    /// `alias`; removing an alternative removes every copy.
    @Test func canonicalAliasSetMainRemovesItFromAlternativesAndClearingRemovesTheAliasKeyOnly() throws {
        // Arrange
        let document: JSONObject = ["alias": "#main:example.org", "alt_aliases": ["#b:example.org", "#a:example.org", "#b:example.org"], "x": true]

        // Act
        let promoted = SharedDocumentMerge.merge(try Self.address(.setMain(try RoomAlias("#b:example.org"))), onto: .present(document), policy: .waitForUser)
        let cleared = SharedDocumentMerge.merge(try Self.address(.clearMain), onto: .present(document), policy: .waitForUser)
        let removed = SharedDocumentMerge.merge(
            try Self.address(.removeAlternative(try RoomAlias("#b:example.org"))), onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(promoted == .write(.content(["alias": "#b:example.org", "alt_aliases": ["#a:example.org"], "x": true])))
        #expect(cleared == .write(.content(["alt_aliases": ["#b:example.org", "#a:example.org", "#b:example.org"], "x": true])))
        #expect(removed == .write(.content(["alias": "#main:example.org", "alt_aliases": ["#a:example.org"], "x": true])))
    }

    /// An alternative added while another member added a different one meanwhile rebases onto that copy and keeps both;
    /// the edits survive their JSON form.
    @Test func canonicalAliasEditRebasesOnAConcurrentChange() throws {
        // Arrange
        let edit = try Self.address(.addAlternative(try RoomAlias("#mine:example.org")))
        let foreign: JSONObject = ["alias": "#main:example.org", "alt_aliases": ["#theirs:example.org"]]
        let edits: [SharedDocumentEdit] = [
            .canonicalAlias(Self.room, .setMain(try RoomAlias("#m:example.org"))), .canonicalAlias(Self.room, .clearMain),
            .canonicalAlias(Self.room, .removeAlternative(try RoomAlias("#r:example.org"))),
            .serverACL(Self.room, .setAllowIPLiterals(true), ServerACLGuard(keeping: Self.own)),
        ]

        // Act
        let rebased = SharedDocumentMerge.merge(edit, onto: .present(foreign), policy: .waitForUser)
        let decoded = try edits.map { try SharedDocumentEdit(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(rebased == .write(.content(["alias": "#main:example.org", "alt_aliases": ["#theirs:example.org", "#mine:example.org"]])))
        #expect(decoded == edits)
    }

    /// Each room-settings edit writes its own state event under the empty key: an address edit `m.room.canonical_alias`
    /// (never `m.room.aliases`), an ACL edit `m.room.server_acl`, and each keeps the room it names.
    @Test func addressAndACLEditsWriteTheirOwnStateEvents() throws {
        // Arrange
        let address = SharedDocumentEdit.canonicalAlias(Self.room, .setMain(try RoomAlias("#m:example.org")))
        let acl = SharedDocumentEdit.serverACL(Self.room, .setAllowIPLiterals(false), ServerACLGuard(keeping: Self.own))

        // Act
        let keys = [try address.documentKey(), try acl.documentKey()]

        // Assert
        #expect(
            keys == [
                .state(Self.room, try EventType("m.room.canonical_alias"), StateKey("")), .state(Self.room, try EventType("m.room.server_acl"), StateKey("")),
            ])
    }
}
