package import FabricJSON

/// Reading request bodies and building answers as plain JSON values: the server model and the in-process peer read the
/// wire as a server or another client does, by member name, so neither depends on Fabric's own content models and each
/// stays an independent counterpart of them.
extension JSONValue {
    /// The member `key` of an object; absent for a missing member or a value that is not an object.
    package func field(_ key: String) -> JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object[JSONKey(key)]
    }

    /// The text of a string value; absent for any other value.
    package var textValue: String? {
        guard case .string(let text) = self else {
            return nil
        }
        return text
    }

    /// The members of an object in order; absent for any other value.
    package var objectMembers: [JSONObject.Member]? {
        guard case .object(let object) = self else {
            return nil
        }
        return object.members
    }

    /// The elements of an array; absent for any other value.
    package var arrayElements: [JSONValue]? {
        guard case .array(let elements) = self else {
            return nil
        }
        return elements
    }

    /// The value of a whole number; absent for any other value or one out of range.
    package var integerValue: Int64? {
        guard case .number(let number) = self else {
            return nil
        }
        do throws(JSONDecodingError) {
            return try number.int64()
        } catch {
            return nil
        }
    }

    /// A copy of an object with the member `key` set to `value` (appended when missing); any other value is returned
    /// unchanged.
    package func setting(_ key: String, to value: JSONValue) -> JSONValue {
        guard case .object(var object) = self else {
            return self
        }
        object[JSONKey(key)] = value
        return .object(object)
    }

    /// A copy of an object without the members named in `keys`; any other value is returned unchanged.
    package func removing(_ keys: [String]) -> JSONValue {
        guard case .object(var object) = self else {
            return self
        }
        for key in keys {
            object[JSONKey(key)] = nil
        }
        return .object(object)
    }

    /// An object whose members are `pairs` in order.
    package static func members(_ pairs: [ModelMember]) -> JSONValue {
        .object(JSONObject(members: pairs.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) }))
    }

    /// A whole number.
    package static func int(_ value: Int) -> JSONValue {
        .number(JSONNumber(value))
    }
}

/// One member of an object built by `JSONValue.members(_:)`: a named value, so builders never pass tuples.
package struct ModelMember: Sendable {
    /// The member name.
    package let key: String
    /// The member value.
    package let value: JSONValue

    /// A member named `key`.
    package init(_ key: String, _ value: JSONValue) {
        self.key = key
        self.value = value
    }
}
