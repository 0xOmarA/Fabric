package import FabricJSON
package import FabricMCP
internal import Foundation

/// A file a model hands a tool (agent access 5.1, 7.7): `{path?, base64?, name?, mime_type?}`, exactly one of `path`
/// and `base64`. `path` is an absolute path on this Mac, read by the client's bridge only after the location check and,
/// while the grant asks for it, the user's Allow; `base64` is for clients without a file system, at most 4 MiB of
/// characters (3 MiB decoded), checked at step 11 before decoding (`too_large`), so the whole request stays under the
/// 5 MiB inbound line bound.
/// `name` and `mime_type` are hints; the MIME type Fabric sends is sniffed from the bytes. The catalog accepts a
/// `FileInput` field only in a tool whose action class takes files (`converse`, `profile`, `roomSettings`, 4.2).
package struct FileInput: SchemaValue, Hashable {
    /// The most characters `base64` may have.
    package static let maximumBase64Characters = 4 * 1_024 * 1_024
    /// The most characters a path may have.
    package static let maximumPathCharacters = 4_096
    /// The most characters a hint may have.
    package static let maximumHintCharacters = 255

    /// Where the bytes come from.
    package let source: FileInputSource
    /// The file name the model suggests, a hint.
    package let name: String?
    /// The MIME type the model suggests, a hint; Fabric sniffs the bytes.
    package let mimeType: String?

    /// A file input from its parts.
    package init(source: FileInputSource, name: String?, mimeType: String?) {
        self.source = source
        self.name = name
        self.mimeType = mimeType
    }

    /// An object with `path` or `base64`, and the optional hints; no other member.
    package static var schema: JSONSchema {
        JSONSchema([
            "type": "object", "additionalProperties": false,
            "description": "A file: exactly one of path (an absolute path on this Mac) and base64 (the bytes, at most 4 MiB of base64 text).",
            "properties": [
                "path": ["type": "string", "maxLength": .number(JSONNumber(Int64(maximumPathCharacters))), "description": "An absolute path on this Mac."],
                "base64": [
                    "type": "string", "maxLength": .number(JSONNumber(Int64(maximumBase64Characters))),
                    "description": "The file's bytes in base64, for clients without a file system.",
                ],
                "name": ["type": "string", "maxLength": .number(JSONNumber(Int64(maximumHintCharacters))), "description": "The file's name."],
                "mime_type": [
                    "type": "string", "maxLength": .number(JSONNumber(Int64(maximumHintCharacters))), "description": "The file's MIME type, a hint.",
                ],
            ],
        ])
    }

    /// Decodes the object; both or neither of `path` and `base64`, an unknown member, a relative path or a value over
    /// its length is refused, the base64 length before anything is decoded.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .object, let members = try? schemaJSON.members() else {
            throw .invalid(JSONPointer.root, .type(.object))
        }
        var path: String?
        var base64: String?
        var name: String?
        var mimeType: String?
        for member in members {
            let pointer = FieldName(checking: member.key.rawValue).map { JSONPointer.root.appending(.member($0)) } ?? JSONPointer.root
            guard member.value.kind == .string, let text = try? member.value.string() else {
                throw .invalid(pointer, .type(.string))
            }
            switch member.key.rawValue {
            case "path":
                guard text.unicodeScalars.count <= Self.maximumPathCharacters else {
                    throw .invalid(pointer, .length)
                }
                path = text
            case "base64":
                // The 4 MiB cap is step 11's, which answers `too_large` before decoding.
                base64 = text
            case "name":
                guard text.unicodeScalars.count <= Self.maximumHintCharacters else {
                    throw .invalid(pointer, .length)
                }
                name = text
            case "mime_type":
                guard text.unicodeScalars.count <= Self.maximumHintCharacters else {
                    throw .invalid(pointer, .length)
                }
                mimeType = text
            default:
                throw .unknown(pointer)
            }
        }
        switch (path, base64) {
        case (.some(let path), .none):
            guard path.hasPrefix("/") else {
                throw .invalid(JSONPointer.root.appending(.member("path")), .pattern)
            }
            source = .path(path)
        case (.none, .some(let text)):
            source = .base64(text)
        case (.some, .some):
            throw .unknown(JSONPointer.root.appending(.member("base64")))
        case (.none, .none):
            throw .missing(JSONPointer.root.appending(.member("path")))
        }
        self.name = name
        self.mimeType = mimeType
    }

    /// The object.
    package func schemaJSON() -> JSONValue {
        var object: JSONObject = [:]
        switch source {
        case .path(let path): object["path"] = .string(path)
        case .base64(let text): object["base64"] = .string(text)
        }
        if let name {
            object["name"] = .string(name)
        }
        if let mimeType {
            object["mime_type"] = .string(mimeType)
        }
        return .object(object)
    }
}

/// Where a file input's bytes come from (agent access 7.7).
package enum FileInputSource: Sendable, Hashable {
    /// An absolute path on this Mac, read by the client's bridge.
    case path(String)
    /// Base64 text the client sent.
    case base64(String)
}

/// Finds a tool's `FileInput` fields (agent access 5.8, 7.7): a top-level field whose schema has `FileInput`'s
/// properties. The catalog refuses one in a class that takes no files; step 11 takes in each.
enum FileFields {
    /// `FileInput`'s properties, which identify its schema whatever documentation the field adds.
    private static let properties: JSONValue? = members(of: FileInput.schema.value)

    /// The `properties` member of a schema object, or `nil` for any other value.
    private static func members(of schema: JSONValue) -> JSONValue? {
        guard case .object(let fields) = schema else {
            return nil
        }
        return fields["properties"]
    }

    /// Whether `field` holds a `FileInput`.
    static func isFileInput(_ field: FieldDescriptor) -> Bool {
        guard let properties, let declared = members(of: field.schema.value) else {
            return false
        }
        return declared == properties
    }

    /// The `FileInput` values of `arguments`, the call's arguments object, for the fields `fields` names, read straight
    /// from the parsed request (step 6 already decoded them once), so a large base64 value is never encoded again; an
    /// absent optional field has none.
    static func values(in arguments: JSONView?, fields: [FieldDescriptor]) throws(ToolError) -> [FileField] {
        guard let arguments else {
            return []
        }
        var found: [FileField] = []
        for field in fields where isFileInput(field) {
            guard let member = arguments[JSONKey(field.name.rawValue)], !member.isNull else {
                continue
            }
            guard let input = try? FileInput(schemaJSON: member) else {
                throw .internalFault(FaultReference.logged("a decoded FileInput did not decode again"))
            }
            found.append(FileField(name: field.name, input: input))
        }
        return found
    }
}
