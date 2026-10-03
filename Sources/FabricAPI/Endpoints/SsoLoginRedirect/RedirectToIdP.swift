package import FabricProtocol

/// Redirect the user's browser to the SSO interface for an IdP.
///
/// `GET /_matrix/client/v3/login/sso/redirect/{idpId}`
///
/// Added in Matrix v1.1.
package struct RedirectToIdP: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = EmptyResponse
    /// The operation.
    package static let operation = OperationID.redirectToIdP
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/login/sso/redirect/{idpId}"

    /// The id of the IdP from the m.login.sso identity_providers array denoting the user's selection.
    package let idpId: String

    /// URI to which the user will be redirected after the homeserver has authenticated the user with SSO.
    package let redirectUrl: String

    /// The action that the user wishes to take at the SSO redirect.
    package let action: RedirectToIdPAction?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        idpId: String,
        redirectUrl: String,
        action: RedirectToIdPAction? = nil
    ) {
        self.idpId = idpId
        self.redirectUrl = redirectUrl
        self.action = action
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("login"),
                .literal("sso"),
                .literal("redirect"),
                .parameter(idpId),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "redirectUrl", value: redirectUrl),
            action.map { QueryItem(name: "action", value: $0.wireValue) }
        ] as [QueryItem?]).compactMap(\.self)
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
        EmptyResponse()
    }
}

/// The values of the RedirectToIdPAction field; other values are kept verbatim.
package enum RedirectToIdPAction: OpenStringEnum {
    /// `login`.
    case login
    /// `register`.
    case register
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [RedirectToIdPAction] { [.login, .register] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .login: "login"
        case .register: "register"
        case .unknown(let value): value
        }
    }
}
