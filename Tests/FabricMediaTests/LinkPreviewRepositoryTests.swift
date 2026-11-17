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

    /// A preview the server failed to fetch in time (a 502 from its own fetch of the page) is kept only for a short,
    /// growing pause: asks within 2 s of the failure reach no server, the first ask at 2 s does, then the next pause is
    /// 4 s, and once the server answers the preview is shown and kept for the hour. Before the fix the failure was kept
    /// for the hour, as if the server had no preview.
    @Test func aPassingFailureIsKeptForAGrowingPauseNotForTheHour() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated, with: .failure(.serverUnavailable(status: 502)))
            let permit = try Self.permit("https://example.com/slow")
            let repository = harness.repository

            // Act
            let failed = await repository.linkPreview(permit)
            await harness.time.advance(by: .seconds(2) - .milliseconds(1))
            _ = await repository.linkPreview(permit)
            let withinTheFirstPause = Self.previewRequests(harness).count
            await harness.time.advance(by: .milliseconds(1))
            _ = await repository.linkPreview(permit)
            let afterTheFirstPause = Self.previewRequests(harness).count
            await harness.time.advance(by: .seconds(4) - .milliseconds(1))
            _ = await repository.linkPreview(permit)
            let withinTheSecondPause = Self.previewRequests(harness).count
            harness.transfers.answer(Self.authenticated, with: .bytes(Self.page))
            await harness.time.advance(by: .milliseconds(1))
            let answered = await repository.linkPreview(permit)
            await harness.time.advance(by: .seconds(3_599))
            _ = await repository.linkPreview(permit)
            let withinTheHour = Self.previewRequests(harness).count

            // Assert
            #expect(failed == .unavailable(.network(.serverUnavailable(status: 502))))
            #expect(withinTheFirstPause == 1)
            #expect(afterTheFirstPause == 2)
            #expect(withinTheSecondPause == 2)
            #expect(answered != failed)
            #expect(withinTheHour == 3)
        }
    }

    /// A link whose preview keeps failing with a timeout, asked every second for 50 minutes, reaches the server 2 s,
    /// 4 s, 8 s ... 512 s apart and then every 600 s: never more often, however often a timeline asks.
    @Test func aLinkThatKeepsFailingIsAskedAtTheGrowingPaceCappedAtTenMinutes() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated, with: .failure(.outcomeUnknown(.timedOutAfterSend)))
            let permit = try Self.permit("https://example.com/never")
            let repository = harness.repository
            var asked: [Int] = []

            // Act
            for second in 0...3_000 {
                let before = Self.previewRequests(harness).count
                _ = await repository.linkPreview(permit)
                if Self.previewRequests(harness).count > before {
                    asked.append(second)
                }
                await harness.time.advance(by: .seconds(1))
            }
            let gaps = zip(asked.dropFirst(), asked).map { $0 - $1 }

            // Assert
            #expect(gaps == [2, 4, 8, 16, 32, 64, 128, 256, 512, 600, 600, 600])
        }
    }

    /// A refusal (403) is an answer: kept for the hour, never asked again within it.
    @Test func aRefusalIsKeptForTheHour() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated, with: .failure(.rejected(.forbidden, status: 403)))
            let permit = try Self.permit("https://example.com/refused")
            let repository = harness.repository

            // Act
            _ = await repository.linkPreview(permit)
            await harness.time.advance(by: .seconds(3_599))
            _ = await repository.linkPreview(permit)
            let withinTheHour = Self.previewRequests(harness).count

            // Assert
            #expect(withinTheHour == 1)
        }
    }

    /// A network change (wake, path restored) ends the pause of a preview that failed with no network: the next ask
    /// reaches the server at once.
    @Test func aNetworkChangeEndsThePauseOfAPassingFailure() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(Self.authenticated, with: .failure(.connectivity(.noPath)))
            let permit = try Self.permit("https://example.com/offline")
            let repository = harness.repository
            _ = await repository.linkPreview(permit)
            harness.transfers.answer(Self.authenticated, with: .bytes(Self.page))

            // Act
            await repository.networkChanged()
            let answered = await repository.linkPreview(permit)

            // Assert
            #expect(Self.previewRequests(harness).count == 2)
            #expect(answered != .unavailable(.network(.connectivity(.noPath))))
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
