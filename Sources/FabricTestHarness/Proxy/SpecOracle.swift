internal import FabricJSON
internal import Foundation

/// Checks a response against the Matrix specification's own schema for its operation.
///
/// The check runs `Tests/Peers/proxy/check_spec.py`: `jsonschema` (Draft 2020-12) over the OpenAPI YAML of the
/// spec checkout, with references resolved across files. It is independent of the proxy and of Fabric, which
/// is what makes it an oracle: a response the `spec-minimum` profile produced must still be a valid response,
/// and must have none of the optional fields the profile is meant to remove.
package struct SpecOracle: Sendable {
    /// Asks the oracle about the body of `response`, which answered `method path`.
    package static func verdict(
        for response: RawJSONResponse, method: HTTPMethod, path: String
    ) async throws(HarnessFailure) -> SpecVerdict {
        let environment = HarnessEnvironment.current
        let head: JSONValue = ["method": .string(method.rawValue), "path": .string(path)]
        let request = Data(head.encoded().dropLast()) + Data(",\"document\":".utf8) + response.body + Data("}".utf8)
        let output = try await CommandRunner.run(
            environment.python.path(),
            [
                environment.peersDirectory.appending(path: "proxy/check_spec.py").path(), "--spec-dir",
                environment.specDirectory.path(),
            ],
            input: request, environment: ["PYTHONDONTWRITEBYTECODE": "1"])
        guard output.status == 0 else {
            throw .counterpart(CounterpartFailure(kind: .checkSpec, message: output.text))
        }
        do {
            let root = try JSONDocument.parse(Array(output.standardOutput.utf8)).root
            guard try root.decode(Bool.self, at: "described") else {
                return .undescribed
            }
            let validity: SchemaValidity =
                try root.decode(Bool.self, at: "valid")
                ? .valid : .invalid(errors: try root.decode([String].self, at: "errors"))
            return .described(validity, omissibleFields: try root.decode([String].self, at: "omissible"))
        } catch {
            /* JSONParseError or JSONDecodingError: the oracle's answer is not the documented shape. */
            throw .malformed(what: "check_spec answer", reason: "\(error)")
        }
    }
}

/// What the oracle found.
///
/// The cases carry only what is meaningful in them: an operation the spec does not describe has no validity
/// and no omissible fields, and a valid body has no violations.
package enum SpecVerdict: Sendable, Equatable {
    /// The spec does not describe the operation at all, so nothing can be said about the body.
    case undescribed
    /// The spec describes the operation; `validity` is the verdict of its schema on the body.
    case described(SchemaValidity, omissibleFields: [String])
}

/// Whether a body validates against the spec's schema for its operation.
package enum SchemaValidity: Sendable, Equatable {
    /// The body validates.
    case valid
    /// The body violates the schema; `errors` are the first violations, each naming the path and the rule.
    case invalid(errors: [String])
}
