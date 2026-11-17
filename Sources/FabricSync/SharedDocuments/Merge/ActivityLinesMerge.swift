internal import FabricJSON

/// `app.fabric.activity_lines`, global and per room (DC 13.3, DESIGN 3.8.8.6): `{"v": 1, "kinds": {kind: value}}`.
///
/// The patch touches only the kinds it names: a value is written, `nil` removes the kind, and every other key (a kind
/// a newer build added, an unknown top-level key) is kept verbatim. The document is written at version 1. A `v` above
/// 1 is a newer build's document, whose values may mean something else: the patch fails its precondition and writes
/// nothing. A `v` that is not a positive integer, or a `kinds` that is not an object, is an entry Fabric cannot
/// decode: the edit waits for the user, and "replace this entry" writes the document afresh with the patch's kinds.
struct ActivityLinesRule: DocumentRule {
    /// The values the patch writes, by kind; `nil` removes the kind.
    let values: [ActivityLineKind: String?]

    /// Version 1 (or none yet) and every named kind already as the patch writes it.
    func isApplied(in document: LatestDocument) -> Bool {
        let object = document.object
        guard case .readable = Self.version(of: object), case .present(let kinds) = Self.kinds(of: object) else {
            return false
        }
        return values.allSatisfy { kind, value in
            switch (value, kinds.stringMember(JSONKey(kind.rawValue))) {
            case (.some(let value), .present(let stored)): value == stored
            case (.none, .absent): true
            case (.some, .absent), (.some, .undecodable), (.none, .present), (.none, .undecodable): false
            }
        }
    }

    /// The document with the named kinds set or removed and `v` at 1.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        var kinds: JSONObject
        switch (Self.version(of: object), Self.kinds(of: object), policy) {
        case (.newer, _, _):
            return .preconditionFailed
        case (.readable, .present(let present), _):
            kinds = present
        case (.readable, .absent, _), (.undecodable, _, .replace), (.readable, .undecodable, .replace):
            kinds = JSONObject()
        case (.undecodable, _, .waitForUser), (.readable, .undecodable, .waitForUser):
            return .entryUndecodable
        }
        for kind in ActivityLineKind.allCases {
            guard let value = values[kind] else {
                continue
            }
            kinds[JSONKey(kind.rawValue)] = value.map { .string($0) }
        }
        return .changed(
            object.setting(ActivityLinesDocument.versionKey, .number(JSONNumber(ActivityLinesDocument.version)))
                .setting(ActivityLinesDocument.kindsKey, .object(kinds)))
    }

    /// The document's version as this build reads it.
    static func version(of object: JSONObject) -> DocumentVersion {
        switch object[ActivityLinesDocument.versionKey] {
        case .none:
            return .readable
        case .some(.number(let number)):
            guard let value = try? number.int64(), value >= 1 else {
                return .undecodable
            }
            return value <= ActivityLinesDocument.version ? .readable : .newer
        case .some(.null), .some(.bool), .some(.string), .some(.array), .some(.object):
            return .undecodable
        }
    }

    /// The `kinds` object.
    static func kinds(of object: JSONObject) -> MemberShape<JSONObject> {
        object.objectMember(ActivityLinesDocument.kindsKey)
    }
}

/// How a build reads an `app.fabric.activity_lines` document's `v`.
enum DocumentVersion: Equatable {
    /// Absent, or a version this build knows.
    case readable
    /// A version above this build's: a newer build's document.
    case newer
    /// Not a positive integer.
    case undecodable
}

extension GlobalActivityLinesPatch {
    /// The merge rule.
    var rule: ActivityLinesRule { ActivityLinesRule(values: values) }
}

extension RoomActivityLinesPatch {
    /// The merge rule.
    var rule: ActivityLinesRule { ActivityLinesRule(values: values) }
}
