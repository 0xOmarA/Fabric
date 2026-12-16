import FabricAPI
import FabricJSON
import FabricTestServer
import Foundation
import Testing

/// The Identity Service API's generated endpoint types (ES 1.2.8, PLAN 2.3) against the specification and the
/// checked-in manifest.
struct IdentityManifestTests {
    /// Every operation of `data/api/identity` (read by a second implementation, Python's `yaml`) is a generated
    /// identity endpoint type with the spec's method and full path, named `identity.<operationId>`; none of them is a
    /// Client-Server endpoint, and the manifest's `identityOperations` records the same metadata as the types.
    @Test func identityManifestMatchesSpecOperations() throws {
        // Arrange
        let output = try SpecFixtures.runPython(Self.operationLister, arguments: [try SpecFixtures.specDirectory().path(percentEncoded: false)])
        #expect(output.status == 0, "\(output.standardError)")
        let spec = try JSONDocument.parse(output.standardOutput).root.elements().map { entry in
            Line(
                operationId: "identity." + (try entry.decode(String.self, at: "operationId")), method: try entry.decode(String.self, at: "method"),
                path: try entry.decode(String.self, at: "path"))
        }
        let manifest = try SpecFixtures.document("manifest.json").root.member("identityOperations").elements().map { entry in
            Metadata(
                operationId: "identity." + (try entry.decode(String.self, at: "operationId")), base: try entry.decode(String.self, at: "base"),
                path: try entry.decode(String.self, at: "path"), effect: try entry.decode(String.self, at: "effect"),
                rateClass: try entry.decode(String.self, at: "rateClass"), auth: try entry.decode(String.self, at: "auth"))
        }

        // Act
        let generated = EndpointCatalog.identityEndpoints.map { endpoint in
            Line(operationId: endpoint.operation.rawValue, method: endpoint.method.rawValue, path: endpoint.base.prefix + endpoint.pathTemplate)
        }
        let metadata = EndpointCatalog.identityEndpoints.map { endpoint in
            Metadata(
                operationId: endpoint.operation.rawValue, base: endpoint.base.rawValue, path: endpoint.pathTemplate,
                effect: endpoint.effect.rawValue, rateClass: endpoint.rateClass.rawValue, auth: endpoint.auth.rawValue)
        }
        let clientServerNames = Set(EndpointCatalog.specEndpoints.map { $0.operation })

        // Assert
        #expect(spec.count == 23)
        #expect(generated.sorted { $0.operationId < $1.operationId } == spec.sorted { $0.operationId < $1.operationId })
        #expect(metadata.sorted { $0.operationId < $1.operationId } == manifest.sorted { $0.operationId < $1.operationId })
        #expect(EndpointCatalog.identityEndpoints.allSatisfy { $0.base.isIdentityService && $0.operation.isIdentityServiceOperation })
        #expect(EndpointCatalog.specEndpoints.allSatisfy { !$0.base.isIdentityService && !$0.operation.isIdentityServiceOperation })
        #expect(clientServerNames.isDisjoint(with: EndpointCatalog.identityEndpoints.map { $0.operation }))
        #expect(OperationID.allCases.filter(\.isIdentityServiceOperation).count == 23)
    }

    /// An identity operation the spec lets carry a token requires the identity server's own token, never the
    /// homeserver's; the ones without `security` send none; the only bodiless write is `POST /account/logout`
    /// (identity-service-api.md:41-45).
    @Test func identityAuthenticatedOperationsRequireTheIdentityToken() throws {
        // Arrange
        let output = try SpecFixtures.runPython(Self.securityLister, arguments: [try SpecFixtures.specDirectory().path(percentEncoded: false)])
        #expect(output.status == 0, "\(output.standardError)")
        let secured = Dictionary(
            uniqueKeysWithValues: try JSONDocument.parse(output.standardOutput).root.members().map { member in
                (member.key.rawValue, try member.value.bool())
            })

        // Act
        let requirements = Dictionary(
            uniqueKeysWithValues: EndpointCatalog.identityEndpoints.map { ($0.operation.rawValue, $0.auth) })
        let bodiless = EndpointCatalog.identityEndpoints
            .filter { ($0.method == .post || $0.method == .put) && $0.operation.models.bodyKind == .none }
            .map { $0.operation }

        // Assert
        #expect(secured.count == 23)
        for (operation, hasToken) in secured {
            #expect(requirements["identity." + operation] == (hasToken ? .identityToken : AuthRequirement.none), "\(operation)")
        }
        #expect(!requirements.values.contains(.accessToken))
        #expect(!requirements.values.contains(.optionalToken))
        #expect(bodiless == [.identityLogout])
        #expect(IdentityLookupUsersV2.effect == .read)
        #expect(IdentityRegisterAccount.effect == .nonIdempotentWrite)
    }

    /// One operation's identity, method and full path.
    private struct Line: Equatable {
        /// The `OperationID` raw value.
        let operationId: String
        /// The HTTP method.
        let method: String
        /// The base path plus the path key.
        let path: String
    }

    /// One operation's generated metadata.
    private struct Metadata: Equatable {
        /// The `OperationID` raw value.
        let operationId: String
        /// The prefix family name.
        let base: String
        /// The path template relative to the family.
        let path: String
        /// The effect class name.
        let effect: String
        /// The rate class name.
        let rateClass: String
        /// The authentication requirement name.
        let auth: String
    }

    /// Lists every operation of `data/api/identity/*.yaml` with its full path, as plain data.
    private static let operationLister = """
        import glob, json, os, sys, yaml

        api = os.path.join(sys.argv[1], 'data/api/identity')
        found = []
        for path in sorted(glob.glob(os.path.join(api, '*.yaml'))):
            with open(path) as handle:
                document = yaml.load(handle, Loader=yaml.CSafeLoader)
            base = document['servers'][0]['variables']['basePath']['default']
            for key, item in (document.get('paths') or {}).items():
                for method, operation in item.items():
                    if method in ('get', 'put', 'post', 'delete'):
                        found.append({'operationId': operation['operationId'], 'method': method.upper(), 'path': base + key.strip()})
        json.dump(found, sys.stdout)
        """

    /// Maps every identity operation to whether its `security` names a token.
    private static let securityLister = """
        import glob, json, os, sys, yaml

        api = os.path.join(sys.argv[1], 'data/api/identity')
        found = {}
        for path in sorted(glob.glob(os.path.join(api, '*.yaml'))):
            with open(path) as handle:
                document = yaml.load(handle, Loader=yaml.CSafeLoader)
            for key, item in (document.get('paths') or {}).items():
                for method, operation in item.items():
                    if method in ('get', 'put', 'post', 'delete'):
                        found[operation['operationId']] = any(entry for entry in operation.get('security') or [])
        json.dump(found, sys.stdout)
        """
}
