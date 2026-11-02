import FabricCore
import FabricJSON
import FabricSync
import FabricWork
import Testing

/// DC 13.3's space documents merged onto chosen latest copies (W4.2, W12.2; R058, R139): `m.space.child` in the space
/// and `m.space.parent` in the child, each one document per state key, unknown keys kept and removal writing `{}`.
struct SpaceDocumentMergeRuleTests {
    /// The space.
    static let space = try! RoomId("!space:example.org")
    /// The child room.
    static let child = try! RoomId("!child:example.org")
    /// The servers of a `via`.
    static let via = [try! ServerName("example.org"), try! ServerName("other.org")]

    /// The keyed child edit of `patch`.
    static func child(_ patch: SpaceChildPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.spaceChild(space: space, child: child, patch))
    }

    /// The keyed parent edit of `patch`.
    static func parent(_ patch: SpaceParentPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.spaceParent(child: child, parent: space, patch))
    }

    /// Setting a child writes `via`, `order` and `suggested` and keeps the event's unknown keys; an order changed by
    /// someone else meanwhile is replaced by the one the edit sets, the rest of their content kept.
    @Test func spaceChildSetKeepsUnknownKeysAndRebasesOverAConcurrentOrderChange() throws {
        // Arrange
        let fields = try SpaceChildFields(via: Self.via, order: SpaceOrderString("b"), suggestion: .suggested)
        let edit = try Self.child(.set(fields))
        let foreign: JSONObject = ["via": ["example.org"], "order": "z", "org.example.pin": true]

        // Act
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
        let onForeign = SharedDocumentMerge.merge(edit, onto: .present(foreign), policy: .waitForUser)

        // Assert
        #expect(onAbsent == .write(.content(["via": ["example.org", "other.org"], "order": "b", "suggested": true])))
        #expect(onForeign == .write(.content(["via": ["example.org", "other.org"], "order": "b", "org.example.pin": true, "suggested": true])))
    }

    /// A set child is applied only when `via`, `order` and `suggested` all match: a document with another order or not
    /// suggested is written again, one matching all three is not.
    @Test func spaceChildSetIsAppliedOnlyWhenViaOrderAndSuggestedMatch() throws {
        // Arrange
        let fields = try SpaceChildFields(via: Self.via, order: SpaceOrderString("b"), suggestion: .suggested)
        let edit = try Self.child(.set(fields))
        let same: JSONObject = ["via": ["example.org", "other.org"], "order": "b", "suggested": true, "x": 1]
        let otherOrder: JSONObject = ["via": ["example.org", "other.org"], "order": "c", "suggested": true]
        let notSuggested: JSONObject = ["via": ["example.org", "other.org"], "order": "b"]
        let otherVia: JSONObject = ["via": ["example.org"], "order": "b", "suggested": true]

        // Act
        let outcomes = [same, otherOrder, notSuggested, otherVia].map { SharedDocumentMerge.merge(edit, onto: .present($0), policy: .waitForUser) }

        // Assert
        #expect(outcomes[0] == .alreadyApplied)
        #expect(outcomes[1] != .alreadyApplied)
        #expect(outcomes[2] != .alreadyApplied)
        #expect(outcomes[3] != .alreadyApplied)
    }

    /// Removing a child writes empty content over a listed child, and nothing over a removed or absent one.
    @Test func spaceChildRemoveWritesEmptyContent() throws {
        // Arrange
        let edit = try Self.child(.remove)

        // Act
        let onListed = SharedDocumentMerge.merge(edit, onto: .present(["via": ["example.org"], "x": 1]), policy: .waitForUser)
        let onRemoved = SharedDocumentMerge.merge(edit, onto: .present([:]), policy: .waitForUser)
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)

        // Assert
        #expect(onListed == .write(.content(JSONObject())))
        #expect(onRemoved == .alreadyApplied)
        #expect(onAbsent == .alreadyApplied)
    }

    /// Setting a canonical parent writes `via` and `canonical: true` and keeps unknown keys.
    @Test func spaceParentSetWritesViaAndKeepsUnknownKeys() throws {
        // Arrange
        let edit = try Self.parent(.set(try SpaceParentFields(via: Self.via, canonical: .canonical)))

        // Act
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
        let onOld = SharedDocumentMerge.merge(edit, onto: .present(["via": ["gone.org"], "org.example.note": "x"]), policy: .waitForUser)

        // Assert
        #expect(onAbsent == .write(.content(["via": ["example.org", "other.org"], "canonical": true])))
        #expect(onOld == .write(.content(["via": ["example.org", "other.org"], "org.example.note": "x", "canonical": true])))
    }

    /// Setting a parent that is not canonical removes an old `canonical: true`, so the room never claims two canonical
    /// parents.
    @Test func spaceParentSetWithoutCanonicalRemovesAnOldCanonical() throws {
        // Arrange
        let edit = try Self.parent(.set(try SpaceParentFields(via: Self.via, canonical: .secondary)))

        // Act
        let outcome = SharedDocumentMerge.merge(edit, onto: .present(["via": ["example.org", "other.org"], "canonical": true]), policy: .waitForUser)

        // Assert
        #expect(outcome == .write(.content(["via": ["example.org", "other.org"]])))
    }

    /// Removing a parent writes `{}` over a claim; a parent already set as asked writes nothing.
    @Test func spaceParentRemoveWritesEmptyContentAndASetParentWritesNothing() throws {
        // Arrange
        let remove = try Self.parent(.remove)
        let set = try Self.parent(.set(try SpaceParentFields(via: Self.via, canonical: .canonical)))
        let claim: JSONObject = ["canonical": true, "via": ["example.org", "other.org"]]

        // Act
        let removed = SharedDocumentMerge.merge(remove, onto: .present(claim), policy: .waitForUser)
        let alreadyRemoved = SharedDocumentMerge.merge(remove, onto: .present([:]), policy: .waitForUser)
        let alreadySet = SharedDocumentMerge.merge(set, onto: .present(claim), policy: .waitForUser)

        // Assert
        #expect(removed == .write(.content(JSONObject())))
        #expect(alreadyRemoved == .alreadyApplied)
        #expect(alreadySet == .alreadyApplied)
    }

    /// A parent edit survives its JSON form unchanged, its document is the child room's `m.space.parent` under the
    /// parent's ID, and a `via` that is empty is refused.
    @Test func spaceParentEditRoundTripsItsJSON() throws {
        // Arrange
        let edits: [SharedDocumentEdit] = [
            .spaceParent(child: Self.child, parent: Self.space, .set(try SpaceParentFields(via: Self.via, canonical: .canonical))),
            .spaceParent(child: Self.child, parent: Self.space, .set(try SpaceParentFields(via: Self.via, canonical: .secondary))),
            .spaceParent(child: Self.child, parent: Self.space, .remove),
        ]

        // Act
        let decoded = try edits.map { try SharedDocumentEdit(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }
        let key = try edits[0].documentKey()
        let empty = Result { () throws(DocumentValueError) in try SpaceParentFields(via: [], canonical: .canonical) }

        // Assert
        #expect(decoded == edits)
        #expect(key == .state(Self.child, try EventType("m.space.parent"), StateKey(Self.space.rawValue)))
        #expect(empty.failure == .outOfRange(.spaceParentVia))
    }
}
