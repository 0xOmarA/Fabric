import FabricAPI
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A homeserver without a policy offer answers with a typed rejection.
@Suite(.scratchDirectory)
struct PolicyServerIntegrationTests {
    @Test
    func missingPolicyIsARejection() async throws {
        try await DirectoryScenario.with { scenario in
            let key = try AccountKey("00112233445566778899aabbccddeeff")
            let sender = try AccountSender(server: scenario.server, account: scenario.alice)
            let readOptions = ReadOptions(base: SendOptions(trace: .random()))
            let policy = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.read(GetWellknownPolicy(), scope: .account(key), options: readOptions)
            }

            #expect(policy == .rejected(.unrecognized, status: 404))
        }
    }
}
