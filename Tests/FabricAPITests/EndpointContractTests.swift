import FabricAPI
import FabricJSON
import FabricTestServer
import Foundation
import Testing

struct EndpointContractTests {
    /// Independently read the methods, paths and identity token requirements from OpenAPI.
    @Test func requestsMatchTheSpecification() throws {
        let spec = try SpecFixtures.specDirectory().path(percentEncoded: false)
        let output = try SpecFixtures.runPython(Self.operations, arguments: [spec])
        try #require(output.status == 0, "\(output.standardError)")
        let document = try JSONDocument.parse(output.standardOutput).root
        for endpoint in EndpointCatalog.specEndpoints + EndpointCatalog.identityEndpoints {
            let id = endpoint.operation.rawValue
            let reference = try document.member(JSONKey(id))
            let method = try reference.decode(String.self, at: "method")
            let path = try reference.decode(String.self, at: "path")
            #expect(endpoint.method.rawValue == method, "\(id)")
            #expect(endpoint.base.prefix + endpoint.pathTemplate == path, "\(id)")
            #expect(endpoint.base.isIdentityService == id.hasPrefix("identity."))
            if endpoint.base.isIdentityService {
                let secured = try reference.decode(Bool.self, at: "secured")
                #expect(endpoint.auth == (secured ? .identityToken : .none), "\(id)")
            } else {
                #expect(endpoint.auth != .identityToken, "\(id)")
            }
        }

        let bodiless = EndpointCatalog.identityEndpoints
            .filter { ($0.method == .post || $0.method == .put) && $0.operation.models.bodyKind == .none }
            .map { $0.operation }
        #expect(bodiless == [.identityLogout])
        #expect(IdentityLookupUsersV2.effect == .read)
        #expect(IdentityRegisterAccount.effect == .nonIdempotentWrite)
        #expect(GetVersions.auth == .optionalToken)
    }

    /// Absolute-address requests never inherit an account token. Revocation can be retried,
    /// while repeating a token exchange or registration can change the outcome.
    @Test func absoluteEndpoints() {
        let endpoints: [any Endpoint.Type] = [
            OAuthRegister.self, OAuthToken.self, OAuthRevoke.self, OAuthDeviceAuthorization.self, SubmitValidationToken.self,
        ]
        for endpoint in endpoints {
            #expect(endpoint.method == .post)
            #expect(endpoint.rateClass == .authentication)
            #expect(endpoint.auth == .none)
            let repeatable = endpoint.operation == .oauthRevoke || endpoint.operation == .submitValidationToken
            #expect(endpoint.effect == (repeatable ? .idempotentWrite : .nonIdempotentWrite))
        }
        #expect(OperationID.submitValidationToken.models.bodyKind == .json)
    }

    private static let operations = """
        import glob, json, os, sys, yaml

        found = {}
        for api, prefix in [('client-server', ''), ('identity', 'identity.')]:
            for path in glob.glob(os.path.join(sys.argv[1], 'data/api', api, '*.yaml')):
                with open(path) as handle:
                    document = yaml.load(handle, Loader=yaml.CSafeLoader)
                base = document['servers'][0]['variables']['basePath']['default']
                for key, item in (document.get('paths') or {}).items():
                    for method, op in item.items():
                        if method in ('get', 'put', 'post', 'delete'):
                            found[prefix + op['operationId']] = dict(
                                method=method.upper(), path=base + key.strip(), secured=any(op.get('security') or []))
        json.dump(found, sys.stdout)
        """
}
