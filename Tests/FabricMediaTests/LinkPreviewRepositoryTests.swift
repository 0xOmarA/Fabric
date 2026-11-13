import FabricAPI
import FabricCore
import FabricMedia
import FabricTestTime
import Foundation
import Testing

/// The repository's URL previews (ES 1.5.8) over a scripted transfer sender and a manual clock: which endpoint is
/// asked, how often, and what an answer with nothing to show gives.
struct LinkPreviewRepositoryTests {
    /// The authenticated endpoint of the current specification.
    static let authenticated = "/_matrix/client/v1/media/preview_url"
    /// The endpoint of servers before v1.11.
    static let legacy = "/_matrix/media/v3/preview_url"
    /// A preview body with a title.
    static let page = Data(#"{"og:title":"A page","og:site_name":"Example","og:description":"About it"}"#.utf8)

    /// One URL is asked for once while its answer is kept: asks within the hour after the answer reach the server
    /// once, and the first ask after the hour reaches it again.
    @Test func previewIsAskedForOncePerHour() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated, with: .bytes(Self.page))
            let permit = try Self.permit("https://example.com/a")

            // Act
            let first = await harness.repository.linkPreview(permit)
            _ = await harness.repository.linkPreview(permit)
            await harness.time.advance(by: .seconds(3_599))
            _ = await harness.repository.linkPreview(permit)
            let withinTheHour = Self.previewRequests(harness)
            await harness.time.advance(by: .seconds(1))
            _ = await harness.repository.linkPreview(permit)

            // Assert
            guard case .preview(let preview) = first else {
                Issue.record("expected a preview, got \(first)")
                return
            }
            #expect(preview.title == "A page")
            #expect(preview.siteName == "Example")
            #expect(preview.summary == "About it")
            #expect(withinTheHour.count == 1)
            #expect(Self.previewRequests(harness).count == 2)
        }
    }

    /// Two rows asking for one link while its request is on its way share that request and its answer.
    @Test func concurrentAsksForOneLinkShareOneRequest() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let gate = FakeGate()
            harness.transfers.answer(Self.authenticated, with: .gated(gate))
            let permit = try Self.permit("https://example.com/shared")
            let repository = harness.repository

            // Act
            async let first = repository.linkPreview(permit)
            await harness.transfers.waitForRequests(1)
            async let second = repository.linkPreview(permit)
            await harness.time.settle()
            gate.open(with: Self.page)
            let answers = await [first, second]

            // Assert
            #expect(Self.previewRequests(harness).count == 1)
            #expect(answers[0] == answers[1])
            #expect(answers.allSatisfy { if case .preview = $0 { true } else { false } })
        }
    }

    /// A server that advertises only versions before v1.11 is asked at the legacy endpoint, with the page's URL.
    @Test func legacyServerIsAskedAtTheLegacyEndpoint() async throws {
        try await RepositoryHarness.with(generation: .legacy) { harness in
            // Arrange
            harness.transfers.answer(Self.legacy, with: .bytes(Self.page))

            // Act
            let outcome = await harness.repository.linkPreview(try Self.permit("https://example.com/old"))

            // Assert
            #expect(harness.transfers.requests == ["\(Self.legacy)?url=https%3A%2F%2Fexample.com%2Fold"])
            #expect(outcome != .unavailable(.empty))
        }
    }

    /// A server of unknown versions that does not recognise the authenticated endpoint is asked once more at the legacy
    /// one, and later downloads use the legacy endpoints.
    @Test func unknownServerThatRejectsTheAuthenticatedEndpointIsAskedAtTheLegacyOne() async throws {
        try await RepositoryHarness.with(generation: .unknown) { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated, with: .failure(.rejected(.unrecognized, status: 404)))
            harness.transfers.answer(Self.legacy, with: .bytes(Self.page))

            // Act
            let outcome = await harness.repository.linkPreview(try Self.permit("https://example.com/unknown"))
            let generation = await harness.repository.endpointGeneration

            // Assert
            #expect(Self.previewRequests(harness).map { String($0.prefix { $0 != "?" }) } == [Self.authenticated, Self.legacy])
            #expect(generation == .legacy)
            guard case .preview(let preview) = outcome else {
                Issue.record("expected a preview, got \(outcome)")
                return
            }
            #expect(preview.title == "A page")
        }
    }

    /// An answer with no title, description or image, and a server that refuses previews, both give nothing to show.
    @Test func emptyAnswerAndRefusalShowNothing() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated + "?url=https%3A%2F%2Fexample.com%2Fempty", with: .bytes(Data(#"{"og:type":"website"}"#.utf8)))
            harness.transfers.answer(
                Self.authenticated + "?url=https%3A%2F%2Fexample.com%2Frefused", with: .failure(.rejected(.forbidden, status: 403)))

            // Act
            let empty = await harness.repository.linkPreview(try Self.permit("https://example.com/empty"))
            let refused = await harness.repository.linkPreview(try Self.permit("https://example.com/refused"))

            // Assert
            #expect(empty == .unavailable(.empty))
            #expect(refused == .unavailable(.network(.rejected(.forbidden, status: 403))))
        }
    }

    /// The permit the policy gives a message holding `url` alone in an unencrypted room.
    static func permit(_ url: String) throws -> PreviewPermit {
        let decision = PreviewPolicy.decide(
            room: .unencrypted, settings: .standard, roomSetting: .allowed, access: .member, links: [MessageLink(text: url, placement: .prose)])
        guard case .request(let permits) = decision, let permit = permits.all.first else {
            throw LinkPreviewTestError.noPermit(decision)
        }
        return permit
    }

    /// The preview requests the fake saw.
    static func previewRequests(_ harness: RepositoryHarness) -> [String] {
        harness.transfers.requests.filter { $0.hasPrefix(authenticated) || $0.hasPrefix(legacy) }
    }
}

/// Why a preview test could not set up.
enum LinkPreviewTestError: Error {
    /// The policy gave no permit.
    case noPermit(PreviewDecision)
}
