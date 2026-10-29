package import FabricStore

/// One reference of the account's `m.image_pack.rooms`: a pack the user enabled for every room, resolved against the
/// store or not.
package struct ImagePackReference: Sendable, Equatable {
    /// The referenced pack: its room and state key.
    package let id: ImagePackID
    /// The pack as the store shows it, or why it does not.
    package let resolution: ImagePackResolution

    /// A reference from its parts.
    package init(id: ImagePackID, resolution: ImagePackResolution) {
        self.id = id
        self.resolution = resolution
    }
}

/// Every pack the account enabled for every room (`image_packs.md`: "a user adds a reference to the pack in their
/// `m.image_pack.rooms` account data event"), listed for the user to see and change.
///
/// `ImagePacks.available` offers only the references that resolve, so without this list a reference to a room the user
/// left, a room the store never held or a pack that was deleted would be invisible and could never be removed, although
/// the specification asks a user to remove the reference to a pack with abusive content (`image_packs.md`, security
/// considerations). Each reference is listed in the document's order, resolved with the same rule `available` uses.
///
/// ```swift
/// let references = try ImagePackReferences.list(in: snapshot)
/// let gone = references.filter { if case .unresolved = $0.resolution { true } else { false } }
/// ```
package enum ImagePackReferences {
    /// The account's references in document order, each resolved or with the reason it is not.
    package static func list<Store: RoomStateQuerying & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [ImagePackReference] {
        var references: [ImagePackReference] = []
        for id in try ImagePacks.enabled(in: store) {
            references.append(ImagePackReference(id: id, resolution: try ImagePacks.resolve(id, as: .enabledGlobally, in: store)))
        }
        return references
    }

    /// Whether the account's `m.image_pack.rooms` references the pack `id`, resolved or not.
    package static func contains<Store: RoomStateQuerying & ~Copyable>(_ id: ImagePackID, in store: borrowing Store) throws(StoreFailure) -> Bool {
        try ImagePacks.enabled(in: store).contains(id)
    }
}
