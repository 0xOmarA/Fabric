package import FabricCore
package import FabricJSON

/// The content of an `m.ignored_user_list` account-data event.
package struct IgnoredUserListContent: JSONCodable, Sendable, Hashable {
    /// The ignored users, in the order the event lists them.
    package var ignoredUsers: [IgnoredUser]
    /// Members of the event other than `ignored_users`, kept verbatim.
    package var extensions: JSONObject

    /// An ignore list.
    package init(ignoredUsers: [IgnoredUser], extensions: JSONObject = JSONObject()) {
        self.ignoredUsers = ignoredUsers
        self.extensions = extensions
    }

    /// Decodes the list; `ignored_users` is required and a key that is not a user ID fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        guard let users = fields.member("ignored_users") else {
            throw JSONDecodingError(.missingKey("ignored_users"))
        }
        var ignored: [IgnoredUser] = []
        for member in try users.members() {
            guard let userId = try? UserId(member.key.rawValue) else {
                let violation = JSONConstraintViolation(rule: "identifier.userId.invalid")
                let path: [JSONPathComponent] = [.key("ignored_users"), .key(member.key)]
                throw JSONDecodingError(path: path, failure: .constraint(violation))
            }
            do {
                ignored.append(try IgnoredUser(userId: userId, json: member.value))
            } catch {
                throw error.prefixed(with: .key(member.key)).prefixed(with: .key("ignored_users"))
            }
        }
        ignoredUsers = ignored
        fields.take("ignored_users")
        extensions = try fields.extensions()
    }

    /// Encodes the ignore list.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        let members = ignoredUsers.map { JSONObject.Member(key: JSONKey($0.userId.rawValue), value: $0.jsonValue()) }
        writer.write("ignored_users", JSONValue.object(JSONObject(members: members)))
        return writer.finish(extensions: extensions)
    }
}

/// One ignored user.
package struct IgnoredUser: Sendable, Hashable {
    /// The ignored user.
    package var userId: UserId
    /// The members of the user's object, which the spec leaves empty, kept verbatim.
    package var extensions: JSONObject

    /// An ignored user.
    package init(userId: UserId, extensions: JSONObject = JSONObject()) {
        self.userId = userId
        self.extensions = extensions
    }

    /// Decodes the object stored under `userId`.
    package init(userId: UserId, json: JSONView) throws(JSONDecodingError) {
        self.userId = userId
        extensions = try JSONObject(json: json)
    }

    /// Encodes the object stored under the user ID.
    package func jsonValue() -> JSONValue {
        .object(extensions)
    }
}
