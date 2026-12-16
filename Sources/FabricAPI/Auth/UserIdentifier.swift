package import FabricJSON

/// How a user names themself when authenticating (`identifier` of login and of `m.login.password`).
package enum UserIdentifier: JSONCodable, Sendable, Hashable {
    /// `m.id.user`: the fully qualified user ID or just its local part.
    case user(String)
    /// `m.id.thirdparty`: a third-party identifier bound to the account.
    case thirdParty(medium: String, address: String, extensions: JSONObject)
    /// `m.id.phone`: a phone number with the country it is written in.
    case phone(country: String, phone: String, extensions: JSONObject)
    /// An identifier type this build does not know, kept verbatim.
    case unknown(type: String, members: JSONObject)

    /// Decodes the identifier by its `type`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let type = try json.decode(String.self, at: "type")
        switch type {
        case "m.id.user":
            self = .user(try json.decode(String.self, at: "user"))
        case "m.id.thirdparty":
            self = .thirdParty(
                medium: try json.decode(String.self, at: "medium"), address: try json.decode(String.self, at: "address"),
                extensions: try json.unmodelledMembers(except: ["type", "medium", "address"]))
        case "m.id.phone":
            self = .phone(
                country: try json.decode(String.self, at: "country"), phone: try json.decode(String.self, at: "phone"),
                extensions: try json.unmodelledMembers(except: ["type", "country", "phone"]))
        default:
            self = .unknown(type: type, members: try json.unmodelledMembers(except: ["type"]))
        }
    }

    /// Encodes the identifier with its `type` first.
    package func jsonValue() -> JSONValue {
        switch self {
        case .user(let user):
            .object(["type": "m.id.user", "user": .string(user)], extensions: JSONObject())
        case .thirdParty(let medium, let address, let extensions):
            .object([
                "type": "m.id.thirdparty",
                "medium": .string(medium),
                "address": .string(address),
            ], extensions: extensions)
        case .phone(let country, let phone, let extensions):
            .object([
                "type": "m.id.phone",
                "country": .string(country),
                "phone": .string(phone),
            ], extensions: extensions)
        case .unknown(let type, let members):
            .object(["type": .string(type)], extensions: members)
        }
    }
}
