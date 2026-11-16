import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import Synchronization
import Testing

/// A program's options changed in place (agent access 4.2, 4.3; audit T-28): `AccessGrantWriter.editGrants` applies
/// each change to the grants as they are stored when it writes, so two quick changes in Settings › Agents both stay.
@Suite(.scratchDirectory)
struct GrantEditTests {
    /// "Ask before renaming conversations" is turned off while a change to the pushes is written: the pushes change
    /// lands between the ask change's read and its write. Both options are stored on every account afterwards (the
    /// breach: each change built whole grants from its own earlier read, so the later write put the earlier option
    /// back and an "ask first" or "don't push" the person set undid itself with no word).
    @Test func aChangeWrittenWhileAnotherIsBeingMadeKeepsBoth() async throws {
        // Arrange
        let world = try await GrantWorld.make("edit-both")
        try await world.approve(on: [GrantWorld.alice, GrantWorld.bob])
        let client = GrantWorld.claude.key
        let interleaved = Mutex(false)
        let writer = world.writer

        // Act
        try await writer.editGrants(of: client) { grant in
            let first = interleaved.withLock { done in
                defer { done = true }
                return !done
            }
            if first {
                try? await writer.editGrants(of: client) { inner in Self.body(inner.body, options: inner.body.options.with(pushes: .withNamesAndText)) }
            }
            let options = grant.body.options
            return Self.body(grant.body, options: options.with(asks: options.asks.setting(.renaming, to: .dontAsk)))
        }
        let stored = try await world.verified().grants[client] ?? []

        // Assert
        #expect(stored.map(\.account) == [GrantWorld.alice, GrantWorld.bob])
        #expect(stored.allSatisfy { $0.body.options.pushes == .withNamesAndText })
        #expect(stored.allSatisfy { $0.body.options.asks == AskChoices(notAsked: [.renaming]) })
    }

    /// An app that is not approved, or holds no grant, has nothing to change: nothing is written.
    @Test func anAppWithNoGrantHasNothingToEdit() async throws {
        // Arrange
        let world = try await GrantWorld.make("edit-none")
        let before = try await world.registry.snapshot().generation

        // Act
        let failure: GrantWriteFailure?
        do throws(GrantWriteFailure) {
            try await world.writer.editGrants(of: GrantWorld.script.key) { $0.body }
            failure = nil
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == .nothingToEdit)
        #expect(try await world.registry.snapshot().generation == before)
    }

    /// `body` with `options`, keeping its scope, consent and approval time.
    private static func body(_ body: GrantBody, options: GrantOptions) -> GrantBody {
        GrantBody(scope: body.scope, options: options, consentedClasses: body.consentedClasses, grantedAt: body.grantedAt)
    }
}
