internal import FabricJSON
internal import FabricProtocol

/// `m.room.image_pack`: one pack's change merged onto the latest copy (DC 13.3). Every member the patch does not name
/// is kept verbatim: other images in their order, the pack's unknown keys, each image's unknown keys. A pack exists
/// when its content has an `images` member (the schema requires it); `{}` is a deleted pack.
///
/// | Patch | Applied when | Precondition |
/// |---|---|---|
/// | create | the content is this new pack (a retried create whose response was lost) | no pack under the key |
/// | describe | `pack[field]` already holds the value (or is absent when cleared) | the pack exists |
/// | addImage | the shortcode holds this very image | the pack exists; the shortcode is free |
/// | renameImage | the old shortcode is gone and the new one is present | the pack exists, the old shortcode is present, the new one free |
/// | describeImage | the image's `body` already holds the value (or is absent when cleared) | the pack and the image exist |
/// | removeImage | the shortcode is gone (or the pack is) | none |
/// | delete | the content is absent or `{}` | none |
///
/// `images` or `pack` that is not an object is an entry the merge cannot decode: the edit waits for the user, or with
/// "replace this entry" starts that member afresh.
extension ImagePackPatch: DocumentRule {
    /// Whether the latest copy already shows the change.
    func isApplied(in document: LatestDocument) -> Bool {
        let object = document.object
        switch self {
        case .create(let description):
            return Self.exists(object) && object.objectMember(Self.imagesKey).isEmptyObject
                && object[Self.packKey].map { $0.isSameValue(as: .object(description.object)) } ?? description.object.members.isEmpty
        case .describe(let field):
            guard Self.exists(object), case .present(let pack) = Self.packMember(of: object) else {
                return false
            }
            return field.value.map { $0.isSameValue(as: pack[field.key]) } ?? !pack.contains(field.key)
        case .addImage(let image):
            guard case .present(let images) = object.objectMember(Self.imagesKey), let existing = images[JSONKey(image.shortcode.rawValue)] else {
                return false
            }
            return existing.isSameValue(as: image.image.jsonValue())
        case .renameImage(let from, let to):
            guard case .present(let images) = object.objectMember(Self.imagesKey) else {
                return false
            }
            return !images.contains(JSONKey(from)) && images.contains(JSONKey(to.rawValue))
        case .describeImage(let shortcode, let body):
            guard case .present(let images) = object.objectMember(Self.imagesKey), case .object(let image)? = images[JSONKey(shortcode)] else {
                return false
            }
            return body.map { JSONValue.string($0).isSameValue(as: image[JSONKey("body")]) } ?? !image.contains(JSONKey("body"))
        case .removeImage(let shortcode):
            switch object.objectMember(Self.imagesKey) {
            case .present(let images): return !images.contains(JSONKey(shortcode))
            case .absent: return true
            case .undecodable: return false
            }
        case .delete:
            return document.isAbsentOrEmpty
        }
    }

    /// The pack's content with the change applied.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        switch self {
        case .create(let description):
            guard !Self.exists(object) else {
                return .preconditionFailed
            }
            let pack: [JSONObject.Member] = description.object.members.isEmpty ? [] : [JSONObject.Member(key: Self.packKey, value: .object(description.object))]
            return .changed(JSONObject(members: [JSONObject.Member(key: Self.imagesKey, value: .object(JSONObject()))] + pack))
        case .describe(let field):
            guard Self.exists(object) else {
                return .preconditionFailed
            }
            let pack: JSONObject
            switch (Self.packMember(of: object), policy) {
            case (.present(let value), _): pack = value
            case (.absent, _), (.undecodable, .replace): pack = JSONObject()
            case (.undecodable, .waitForUser): return .entryUndecodable
            }
            let updated = pack.setting(field.key, field.value)
            return .changed(object.setting(Self.packKey, updated.members.isEmpty ? nil : .object(updated)))
        case .addImage(let image):
            return Self.editImages(of: object, policy: policy) { images in
                guard !images.contains(JSONKey(image.shortcode.rawValue)) else {
                    return nil
                }
                return images.setting(JSONKey(image.shortcode.rawValue), image.image.jsonValue())
            }
        case .renameImage(let from, let to):
            return Self.editImages(of: object, policy: policy) { images in
                guard images.contains(JSONKey(from)), !images.contains(JSONKey(to.rawValue)) else {
                    return nil
                }
                return JSONObject(members: images.members.map { $0.key == JSONKey(from) ? JSONObject.Member(key: JSONKey(to.rawValue), value: $0.value) : $0 })
            }
        case .describeImage(let shortcode, let body):
            return Self.editImages(of: object, policy: policy) { images in
                guard case .object(let image)? = images[JSONKey(shortcode)] else {
                    return nil
                }
                return images.setting(JSONKey(shortcode), .object(image.setting(JSONKey("body"), body.map(JSONValue.string))))
            }
        case .removeImage(let shortcode):
            return Self.editImages(of: object, policy: policy) { images in images.setting(JSONKey(shortcode), nil) }
        case .delete:
            return .changed(JSONObject())
        }
    }

    /// Whether `object` is a pack rather than an absent or deleted one.
    private static func exists(_ object: JSONObject) -> Bool {
        object.contains(imagesKey)
    }

    /// The pack's `pack` object.
    private static func packMember(of object: JSONObject) -> MemberShape<JSONObject> {
        object.objectMember(packKey)
    }

    /// `object` with its `images` replaced by what `edit` makes of them; `edit` returning `nil` fails the precondition,
    /// and so does a pack that does not exist.
    private static func editImages(of object: JSONObject, policy: UndecodableEntryPolicy, _ edit: (JSONObject) -> JSONObject?) -> ContentChange {
        let images: JSONObject
        switch (object.objectMember(imagesKey), policy) {
        case (.present(let value), _): images = value
        case (.absent, _): return .preconditionFailed
        case (.undecodable, .replace): images = JSONObject()
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        guard let edited = edit(images) else {
            return .preconditionFailed
        }
        return .changed(object.setting(imagesKey, .object(edited)))
    }

    /// `images`.
    private static let imagesKey: JSONKey = "images"
    /// `pack`.
    private static let packKey: JSONKey = "pack"
}

extension MemberShape<JSONObject> {
    /// Whether the member is an object without members.
    var isEmptyObject: Bool {
        switch self {
        case .present(let object): object.members.isEmpty
        case .absent, .undecodable: false
        }
    }
}
