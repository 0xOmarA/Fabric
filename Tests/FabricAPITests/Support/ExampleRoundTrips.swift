import FabricAPI
import FabricJSON

/// The models used by the example and schema checks. A raw or empty response has no JSON model.
struct OperationModels {
    let bodyKind: RequestBodyKind
    let request: (any JSONCodable.Type)?
    let response: (any JSONCodable.Type)?
}

extension SpecFixtures.Example {
    /// A missing model is distinct from a model rejecting an example.
    func roundTrip(_ view: JSONView) throws(JSONDecodingError) -> JSONValue? {
        switch (kind, status) {
        case ("request", _):
            return try operation.models.request?.init(json: view).jsonValue()
        case ("response", .some(let status)) where (200..<300).contains(status):
            return try operation.models.response?.init(json: view).jsonValue()
        default:
            if case .object(let object) = value, object["flows"] != nil {
                return try UIAChallenge(json: view).jsonValue()
            }
            return try MatrixErrorBody(json: view).jsonValue()
        }
    }
}

extension RequestBody {
    /// The actual body kind, checked independently against the generated table.
    var kind: RequestBodyKind {
        switch self {
        case .none: .none
        case .json: .json
        case .form: .form
        case .file: .file
        }
    }
}

/// The spec distinguishes these body kinds even where a request has no JSON model.
enum RequestBodyKind: Sendable, Hashable, CaseIterable {
    /// No body and no `Content-Type`.
    case none
    /// A JSON object.
    case json
    /// An `application/x-www-form-urlencoded` form.
    case form
    /// A staged file.
    case file
}
