import FabricAPI
import FabricJSON
import FabricTestServer
import Foundation
import Testing

/// The set of operations the generated endpoint types cover, against the manifest and the specification.
struct ManifestTests {
    /// The generated endpoint types are exactly the operations of the specification, with the method and
    /// path the OpenAPI files give them (read by a second implementation, Python's `yaml`), plus the four
    /// OAuth endpoints and the `submit_url` token submission, which are not spec operations; the metadata of
    /// every type equals the checked-in manifest. `OperationID` also holds the 23 Identity Service API operations
    /// (`IdentityManifestTests`).
    @Test func manifestMatchesSpecOperations() throws {
        // Arrange
        let manifest = try SpecFixtures.manifest()
        let output = try SpecFixtures.runPython(Self.operationLister, arguments: [try SpecFixtures.specDirectory().path(percentEncoded: false)])
        #expect(output.status == 0, "\(output.standardError)")
        let specOperations = try JSONDocument.parse(output.standardOutput).root.elements().map { entry in
            SpecOperationLine(
                operationId: try entry.decode(String.self, at: "operationId"), method: try entry.decode(String.self, at: "method"),
                path: try entry.decode(String.self, at: "path"))
        }

        // Act
        let generated = EndpointCatalog.specEndpoints.map { endpoint in
            SpecOperationLine(
                operationId: endpoint.operation.rawValue, method: endpoint.method.rawValue,
                path: endpoint.base.prefix + endpoint.pathTemplate)
        }
        let swiftMetadata = EndpointCatalog.specEndpoints.map { endpoint in
            SpecFixtures.ManifestOperation(
                operationId: endpoint.operation.rawValue, file: nil, method: endpoint.method.rawValue, base: endpoint.base.rawValue,
                path: endpoint.pathTemplate, effect: endpoint.effect.rawValue, rateClass: endpoint.rateClass.rawValue,
                auth: endpoint.auth.rawValue, specOperation: true)
        }

        // Assert
        #expect(specOperations.count == 166)
        #expect(generated.sorted { $0.operationId < $1.operationId } == specOperations.sorted { $0.operationId < $1.operationId })
        #expect(OperationID.allCases.count == 194)
        #expect(OperationID.allCases.filter { $0.isSpecOperation && !$0.isIdentityServiceOperation }.count == 166)
        let manifestSpec = manifest.filter(\.specOperation).map { entry in
            SpecFixtures.ManifestOperation(
                operationId: entry.operationId, file: nil, method: entry.method, base: entry.base, path: entry.path,
                effect: entry.effect, rateClass: entry.rateClass, auth: entry.auth, specOperation: true)
        }
        #expect(swiftMetadata.sorted { $0.operationId < $1.operationId } == manifestSpec.sorted { $0.operationId < $1.operationId })
        #expect(manifest.filter { !$0.specOperation }.map(\.operationId).sorted() == Self.absoluteOperations.map(\.rawValue).sorted())
    }

    /// The four OAuth server endpoints and the `submit_url` token submission are `Endpoint` types whose metadata
    /// the manifest records with `specOperation` false, and `OperationID` flags them the same way; the submission
    /// sends the Identity Service API's JSON body.
    @Test func oauthEndpointsAreListedAsNonSpecOperations() throws {
        // Arrange
        let manifest = try SpecFixtures.manifest().filter { !$0.specOperation }

        // Act
        let swift: [(OperationID, HTTPMethod, EffectClass, RateClass, AuthRequirement)] = [
            (OAuthRegister.operation, OAuthRegister.method, OAuthRegister.effect, OAuthRegister.rateClass, OAuthRegister.auth),
            (OAuthToken.operation, OAuthToken.method, OAuthToken.effect, OAuthToken.rateClass, OAuthToken.auth),
            (OAuthRevoke.operation, OAuthRevoke.method, OAuthRevoke.effect, OAuthRevoke.rateClass, OAuthRevoke.auth),
            (
                OAuthDeviceAuthorization.operation, OAuthDeviceAuthorization.method, OAuthDeviceAuthorization.effect,
                OAuthDeviceAuthorization.rateClass, OAuthDeviceAuthorization.auth
            ),
            (
                SubmitValidationToken.operation, SubmitValidationToken.method, SubmitValidationToken.effect,
                SubmitValidationToken.rateClass, SubmitValidationToken.auth
            ),
        ]

        // Assert
        #expect(manifest.count == 5)
        for (operation, method, effect, rate, auth) in swift {
            let entry = try #require(manifest.first { $0.operationId == operation.rawValue })
            #expect(!operation.isSpecOperation)
            #expect(entry.method == method.rawValue)
            #expect(entry.effect == effect.rawValue)
            #expect(entry.rateClass == rate.rawValue)
            #expect(entry.auth == auth.rawValue)
            #expect(entry.base == "absolute")
        }
        #expect(OperationID.submitValidationToken.models.bodyKind == .json)
    }

    /// `/versions` sends a token when the scope has one, as its `security` (`{}` or a token) and versions.yaml:37-40
    /// ask ("clients should include authentication in the request to get all the features available for the
    /// logged-in user"), while discovery's anonymous scope still sends none; the manifest records the same.
    @Test func versionsSendsTheTokenWhenTheScopeHasOne() throws {
        // Arrange
        let manifest = try SpecFixtures.manifest()

        // Act
        let entry = try #require(manifest.first { $0.operationId == OperationID.getVersions.rawValue })

        // Assert
        #expect(GetVersions.auth == .optionalToken)
        #expect(entry.auth == AuthRequirement.optionalToken.rawValue)
    }

    /// The manifest, the error codes and the examples checked in under `Tests/Fixtures/spec` are what the
    /// generator prints for the specification checkout, so a spec update shows up here as a failure and
    /// never as silent drift.
    @Test func checkedInFixturesAreCurrentWithTheSpecification() throws {
        // Arrange
        let spec = try SpecFixtures.specDirectory().path(percentEncoded: false)
        let script = SpecFixtures.repositoryRoot.appending(path: "scripts/gen-endpoints.rb").path(percentEncoded: false)
        let ruby = URL(filePath: "/usr/bin/ruby")

        // Act
        let printed = try ["--manifest", "--error-codes", "--examples"].map { flag in
            try SpecFixtures.run(ruby, arguments: [script, "--spec", spec, flag])
        }
        let stored = try ["manifest.json", "error-codes.json", "examples.json"].map { try SpecFixtures.fixture($0) }

        // Assert
        for (output, bytes) in zip(printed, stored) {
            #expect(output.status == 0, "\(output.standardError)")
            #expect(Array(output.standardOutput) == bytes)
        }
    }

    /// The operations Python reads from the OpenAPI files: id, method and full path.
    private struct SpecOperationLine: Equatable {
        /// The `operationId`.
        let operationId: String
        /// The HTTP method.
        let method: String
        /// The server base path plus the path key.
        let path: String
    }

    /// The identifiers of the operations at absolute addresses: the OAuth endpoints and the `submit_url`.
    private static let absoluteOperations: [OperationID] = [
        .oauthRegister, .oauthToken, .oauthRevoke, .oauthDeviceAuthorization, .submitValidationToken,
    ]

    /// Lists every operation of `data/api/client-server/*.yaml` with its full path, as plain data.
    private static let operationLister = """
        import glob, json, os, sys, yaml

        api = os.path.join(sys.argv[1], 'data/api/client-server')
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
}
