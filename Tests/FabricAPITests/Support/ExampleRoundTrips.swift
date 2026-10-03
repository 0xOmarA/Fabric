import FabricAPI
import FabricJSON

/// Which model decodes and re-encodes a spec example.
enum ExampleRoundTrips {
    /// The round trip of the model that `example` belongs to, or `nil` when it has none.
    static func roundTrip(for example: SpecFixtures.Example) throws -> ExampleRoundTrip? {
        guard let operation = OperationID(rawValue: example.operationId) else {
            throw FixtureError.malformed(example.operationId)
        }
        let codec = EndpointCatalog.exampleCodec(for: operation)
        switch (example.kind, example.status) {
        case ("request", _):
            return codec.request
        case ("response", .some(let status)) where (200..<300).contains(status):
            return codec.response
        default:
            return errorRoundTrip(for: example.value)
        }
    }

    /// The model of a non-success body: the UIA challenge when it carries `flows`, the Matrix error otherwise.
    private static func errorRoundTrip(for value: JSONValue) -> ExampleRoundTrip {
        guard case .object(let object) = value, object["flows"] != nil else {
            return { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try MatrixErrorBody(json: view).jsonValue() }
        }
        return { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UIAChallenge(json: view).jsonValue() }
    }
}
