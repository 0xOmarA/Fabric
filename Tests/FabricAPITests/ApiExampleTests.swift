import FabricAPI
import FabricJSON
import Foundation
import Testing

/// The examples of the specification's OpenAPI files through the generated models.
struct ApiExampleTests {
    /// Every request and response example of the specification decodes into its model and encodes back to
    /// the same members, so no member of any example is lost or invented. Error examples go through the
    /// error body and the UIA challenge, which are the models those statuses carry.
    @Test func everySpecExampleRequestAndResponseRoundTrips() throws {
        // Arrange
        let examples = try SpecFixtures.examples()

        // Act
        let outcomes = try examples.map { example -> ExampleOutcome in
            let view = try SpecFixtures.view(of: example.value)
            guard let round = try roundTrip(example) else {
                return ExampleOutcome(example: example, result: .noModel)
            }
            let encoded: JSONValue
            do throws(JSONDecodingError) {
                encoded = try round(view)
            } catch {
                return ExampleOutcome(example: example, result: .decodeFailed(Self.summary(of: error)))
            }
            let same = SpecFixtures.normalised(encoded) == SpecFixtures.normalised(example.value)
            return ExampleOutcome(example: example, result: same ? .equal : .changed(encoded))
        }

        // Assert
        let failures = outcomes.filter { $0.result != .equal && $0.result != .noModel }
        #expect(examples.count >= 250, "only \(examples.count) examples were found")
        #expect(failures.isEmpty, "\(failures.map(\.description).joined(separator: "\n"))")
        let withoutModel = outcomes.filter { $0.result == .noModel }.map { "\($0.example.operationId) \($0.example.kind) \($0.example.status ?? 0)" }
        #expect(withoutModel == Self.examplesWithoutModel, "\(withoutModel)")
    }

    /// The examples that are not decoded into a model on purpose: the `/sync` response stays raw bytes for
    /// the streaming reader of FabricSync, which is checked against nio and tuwunel there (weaker oracle:
    /// none here).
    static let examplesWithoutModel = ["sync response 200"]

    /// The path and reason of a decoding error on one line.
    private static func summary(of error: JSONDecodingError) -> String {
        let path = error.path.map { component -> String in
            switch component {
            case .key(let key): key.rawValue
            case .index(let index): "[\(index)]"
            }
        }
        return "\(path.joined(separator: ".")): \(error.failure)"
    }

    /// The round trip of the model that `example` belongs to, or `nil` when it has none.
    private func roundTrip(_ example: SpecFixtures.Example) throws -> ExampleRoundTrip? {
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
            return Self.errorRoundTrip(for: example.value)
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

/// What happened to one example.
private struct ExampleOutcome: CustomStringConvertible {
    /// The example.
    let example: SpecFixtures.Example
    /// How it went.
    let result: Verdict

    /// How one example went.
    enum Verdict: Equatable {
        /// Decoded and encoded back to the same members.
        case equal
        /// No model decodes this example.
        case noModel
        /// The model refused the example.
        case decodeFailed(String)
        /// The model encoded something else.
        case changed(JSONValue)
    }

    /// The operation, kind, status and what went wrong.
    var description: String {
        "\(example.operationId) \(example.kind) \(example.status ?? 0) \(example.name): \(result)"
    }
}
