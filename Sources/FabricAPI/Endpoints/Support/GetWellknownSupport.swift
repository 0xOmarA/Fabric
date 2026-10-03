package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Gets homeserver contacts and support details.
///
/// `GET /.well-known/matrix/support`
///
/// Added in Matrix v1.10.
package struct GetWellknownSupport: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetWellknownSupportResponse
    /// The operation.
    package static let operation = OperationID.getWellknownSupport
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.wellKnown
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/support"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("support")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .none
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// A way to contact the server administrator.
package struct GetWellknownSupportResponseContacts: JSONCodable, Equatable {
    /// A Matrix User ID representing the administrator.
    package let matrixId: UserId?

    /// An email address to reach the administrator.
    package let emailAddress: String?

    /// An informal description of what the contact methods are used for.
    package let role: GetWellknownSupportResponseContactsRole

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        matrixId: UserId? = nil,
        emailAddress: String? = nil,
        role: GetWellknownSupportResponseContactsRole,
        extensions: JSONObject = JSONObject()
    ) {
        self.matrixId = matrixId
        self.emailAddress = emailAddress
        self.role = role
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        matrixId = try json.decodeOptional(UserId.self, at: "matrix_id")
        emailAddress = try json.decodeOptional(String.self, at: "email_address")
        role = try json.decode(GetWellknownSupportResponseContactsRole.self, at: "role")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                matrixId.map { JSONObject.Member(key: "matrix_id", value: $0.jsonValue()) },
                emailAddress.map { JSONObject.Member(key: "email_address", value: $0.jsonValue()) },
                JSONObject.Member(key: "role", value: role.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["matrix_id", "email_address", "role"]
}

/// A JSON object defined by the specification (GetWellknownSupportResponse).
package struct GetWellknownSupportResponse: JSONCodable, Equatable {
    /// Ways to contact the server administrator.
    package let contacts: [GetWellknownSupportResponseContacts]?

    /// The URL of a page to give users help specific to the homeserver, like extra login/registration steps.
    package let supportPage: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        contacts: [GetWellknownSupportResponseContacts]? = nil,
        supportPage: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.contacts = contacts
        self.supportPage = supportPage
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        contacts = try json.decodeOptional([GetWellknownSupportResponseContacts].self, at: "contacts")
        supportPage = try json.decodeOptional(String.self, at: "support_page")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                contacts.map { JSONObject.Member(key: "contacts", value: $0.jsonValue()) },
                supportPage.map { JSONObject.Member(key: "support_page", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["contacts", "support_page"]
}

/// An informal description of what the contact methods are used for.
package enum GetWellknownSupportResponseContactsRole: OpenStringEnum {
    /// `m.role.admin`.
    case mRoleAdmin
    /// `m.role.security`.
    case mRoleSecurity
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetWellknownSupportResponseContactsRole] { [.mRoleAdmin, .mRoleSecurity] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .mRoleAdmin: "m.role.admin"
        case .mRoleSecurity: "m.role.security"
        case .unknown(let value): value
        }
    }
}
