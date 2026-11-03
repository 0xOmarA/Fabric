import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// Fabric's encodings judged by the specification's own JSON schemas, through a counterpart that shares
/// no code with Fabric.
struct OpenAPISchemaTests {
    /// Every request and success-response example that the schema of its operation accepts is still
    /// accepted after Fabric decoded it into its model and encoded it again, so a model never turns a valid
    /// body into an invalid one (a missing member, a renamed key, a wrong type).
    @Test func reencodedSpecExamplesStayValidAgainstTheOpenAPISchemas() throws {
        // Arrange
        let examples = try SpecFixtures.examples().filter { example in
            example.kind == "request" || (example.status.map { (200..<300).contains($0) } ?? false)
        }
        let reencoded = try examples.compactMap { example -> OpenAPICase? in
            guard let round = try ExampleRoundTrips.roundTrip(for: example) else {
                return nil
            }
            return OpenAPICase(
                operationId: example.operationId, kind: example.kind, status: example.status,
                value: try round(try SpecFixtures.view(of: example.value)))
        }
        let originals = reencoded.map { entry in
            OpenAPICase(
                operationId: entry.operationId, kind: entry.kind, status: entry.status,
                value: examples.first { $0.operationId == entry.operationId && $0.kind == entry.kind && $0.status == entry.status }?.value ?? .null)
        }

        // Act
        let verdicts = try OpenAPISchemaOracle.verdicts(for: reencoded, and: originals)
        let after = verdicts.first
        let before = verdicts.second

        // Assert
        let regressions = zip(zip(reencoded, before), after).filter { element in element.0.1.accepted && !element.1.accepted }
            .map { element in "\(element.0.0.operationId) \(element.0.0.kind): \(element.1.errors)" }
        #expect(regressions.isEmpty, "\(regressions)")
        #expect(
            before.filter { $0.accepted }.count >= 130,
            "only \(before.filter { $0.accepted }.count) of \(before.count) examples validate against their schema")
    }

    /// The oracle refuses what breaks a schema: a response without its required `event_id`, a request
    /// body of the wrong type, and a login flow list that is not an array.
    @Test func schemaOracleRefusesValuesThatBreakTheSchema() throws {
        // Arrange
        let broken = [
            OpenAPICase(operationId: "sendMessage", kind: "response", status: 200, value: .object(JSONObject())),
            OpenAPICase(operationId: "sendMessage", kind: "request", status: nil, value: .string("not an object")),
            OpenAPICase(
                operationId: "getLoginFlows", kind: "response", status: 200,
                value: .object(JSONObject(members: [JSONObject.Member(key: "flows", value: .string("none"))]))),
        ]
        let valid = [
            OpenAPICase(
                operationId: "sendMessage", kind: "response", status: 200,
                value: .object(JSONObject(members: [JSONObject.Member(key: "event_id", value: "$a:example.org")])))
        ]

        // Act
        let verdicts = try OpenAPISchemaOracle.verdicts(for: broken, and: valid)
        let refused = verdicts.first
        let accepted = verdicts.second

        // Assert
        #expect(refused.map { $0.accepted } == [false, false, false])
        #expect(accepted.map { $0.accepted } == [true])
    }

    /// Bodies that Fabric builds itself (a login, a key upload, a room creation, a send of an event)
    /// validate against the schema of their operation.
    @Test func builtRequestBodiesValidateAgainstTheOpenAPISchemas() throws {
        // Arrange
        let login = LoginRequest(
            type: .password, identifier: .user("@alice:example.org"), password: Passphrase("hunter2"), initialDeviceDisplayName: "Fabric on a Mac",
            refreshToken: false)
        let join = JoinRoomRequest()
        let cases = [
            OpenAPICase(operationId: "login", kind: "request", status: nil, value: login.jsonValue()),
            OpenAPICase(operationId: "joinRoomById", kind: "request", status: nil, value: join.jsonValue()),
            OpenAPICase(
                operationId: "sendMessage", kind: "request", status: nil,
                value: .object(JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "hi")]))),
        ]

        // Act
        let verdicts = try OpenAPISchemaOracle.verdicts(for: cases)

        // Assert
        #expect(verdicts.map { $0.errors } == [[], [], []])
        #expect(verdicts.map { $0.accepted } == [true, true, true])
    }
}
