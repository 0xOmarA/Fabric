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
    ) throws(HarnessFailure) -> SpecVerdict {
        let environment = HarnessEnvironment.current
        let head: JSONValue = ["method": .string(method.rawValue), "path": .string(path)]
        let request = Data(head.encoded().dropLast()) + Data(",\"document\":".utf8) + response.body + Data("}".utf8)
        let output = try CommandRunner.run(
            environment.python.path(),
            [
                environment.peersDirectory.appending(path: "proxy/check_spec.py").path(), "--spec-dir",
                environment.specDirectory.path(),
            ],
            input: request, environment: ["PYTHONDONTWRITEBYTECODE": "1"])
        guard output.status == 0 else {
            throw .counterpart(CounterpartFailure(kind: "check_spec", message: output.text))
        }
        do {
            let root = try JSONDocument.parse(Array(output.standardOutput.utf8)).root
            return SpecVerdict(
                isDescribed: try root.decode(Bool.self, at: "described"),
                isValid: try root.decode(Bool.self, at: "valid"),
                errors: try root.decode([String].self, at: "errors"),
                omissibleFields: try root.decode([String].self, at: "omissible"))
        } catch {
            /* JSONParseError or JSONDecodingError: the oracle's answer is not the documented shape. */
            throw .malformed(what: "check_spec answer", reason: "\(error)")
        }
    }
}

/// What the oracle found.
package struct SpecVerdict: Sendable, Equatable {
    /// Whether the spec describes the operation at all; when not, nothing else is meaningful.
    package let isDescribed: Bool
    /// Whether the body validates against the spec's schema.
    package let isValid: Bool
    /// The first schema violations, if any.
    package let errors: [String]
    /// Paths of the optional fields present in the body that a minimal server would have left out.
    package let omissibleFields: [String]
}
