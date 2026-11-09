import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The generic kit itself (agent access 17.4, 17.5): the generated index holds every scenario file's cases, every served
/// tool has one, a case's oracle fails when its effect probe reads the wrong thing, and a member no case registers and no
/// rule can synthesise stops the case instead of being guessed. So a broken kit piece fails here, not silently in the
/// generic tests. The generated suites run exactly the index's cases once per body function and era, and a generic case
/// runs holding one of the process's generic case slots. The tests that run a case each build their own `ProcessRig`,
/// scratch scope and `ServerFarm` tenant (`MCPScenario.with`), so the suite runs without `.serialized`; each holds a
/// generic case slot while it runs (`.genericCaseSlot`, its reason at `GenericCaseSlots`).
@Suite(.scratchDirectory, .genericCaseSlot)
struct GenericKitTests {
    /// Every provider of the generated index contributes its cases, its `toolCase` first and `fixture_moderate` one per
    /// moderation value, each provider one tool, so the generic tests run each registered case.
    @Test func indexYieldsEveryRegisteredCase() {
        // Arrange
        let providers = ToolCaseIndex.providers

        // Act
        let cases = GenericCases.all

        // Assert
        #expect(providers.allSatisfy { provider in provider.toolCases.first?.tool == provider.toolCase.tool })
        #expect(cases.filter { $0.tool == "fixture_moderate" }.count == 4)
        #expect(Set(cases.map(\.tool)).count == providers.count)
    }

    /// The generated suites of `Generic/Generated/` run what one suite per body over `GenericCases.all` ran (W12.7f): for
    /// each body file of `Generic/` (which declares no test of its own) and each of its functions, one generated test per
    /// provider of the index over that provider's `toolCases` in both eras, calling that function. So together they
    /// cover `GenericCases.all` once per body function and era, none left out and none run twice. The suites are read as
    /// the compiler reads them, so a suite that skips a provider, names another provider's cases, calls another body or
    /// leaves out an era fails here. The body files are found beside this file (Framework/), in Generic/.
    @Test func generatedSuitesCoverEveryCaseOfEveryBody() throws {
        // Arrange
        let generic = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Generic", directoryHint: .isDirectory)
        let bodies = try GenericSuiteSource.bodies(in: generic)
        let providers = Dictionary(uniqueKeysWithValues: ToolCaseIndex.providers.map { (String(describing: $0), $0) })
        let eras = [MCPClientEra.modern, .legacy]

        // Act
        let generated = try GenericSuiteSource.generatedTests(in: generic.appending(path: "Generated", directoryHint: .isDirectory))
        let covered = generated.flatMap { test in
            (providers[test.provider]?.toolCases ?? []).flatMap { toolCase in
                test.eras.map { "\(test.body).\(test.function) \(toolCase.testDescription) \($0.rawValue)" }
            }
        }

        // Assert
        let expected = bodies.flatMap { body in
            body.functions.flatMap { function in
                GenericCases.all.flatMap { toolCase in eras.map { "\(body.name).\(function) \(toolCase.testDescription) \($0.rawValue)" } }
            }
        }
        #expect(bodies.map(\.name) == ["AnnotationsGeneric", "ArgumentsGeneric"])
        #expect(bodies.allSatisfy { !$0.functions.isEmpty && !$0.declaresTests })
        #expect(generated.filter { providers[$0.provider] == nil }.map(\.provider) == [])
        #expect(covered.sorted() == expected.sorted())
    }

    /// A case of a suite that carries `.genericCaseSlot` runs holding a slot, so a generic body it calls runs; outside
    /// one, the body refuses at once with `notHeld`, before it builds a rig.
    @Test func aCaseOfTheSuiteRunsHoldingAGenericCaseSlot() async throws {
        // Arrange
        let outside = Task.detached { () -> GenericCaseSlotFailure? in
            do throws(GenericCaseSlotFailure) {
                try GenericCaseSlots.required()
                return nil
            } catch {
                return error
            }
        }

        // Act
        let refusedOutside = await outside.value

        // Assert
        #expect(GenericCaseSlots.holdsSlot)
        #expect(throws: Never.self) { try GenericCaseSlots.required() }
        #expect(refusedOutside == .notHeld)
    }

    /// On a pool of one slot, a second run waits until the first gives its slot back: the pool counts it waiting before
    /// its body starts, and it runs holding the slot once the first ends, after which no slot is held.
    @Test func aRunWaitsWhileEverySlotIsHeld() async throws {
        // Arrange
        let pool = HarnessPool(capacity: 1, environment: .current)
        let (secondRan, ran) = AsyncStream<Void>.makeStream()

        // Act
        let (winner, second) = try await GenericCaseSlots.run(in: pool) { () async -> (SlotRaceWinner?, Task<Bool, any Error>) in
            let second = Task {
                try await GenericCaseSlots.run(in: pool) { () async -> Bool in
                    ran.yield()
                    return GenericCaseSlots.holdsSlot
                }
            }
            return (await Self.firstOf(pool: pool, secondRan: secondRan), second)
        }
        let secondHeld = try await second.value
        let heldAfter = await pool.heldSlots

        // Assert
        #expect(winner == .secondWaits)
        #expect(secondHeld)
        #expect(heldAfter == 0)
    }

    /// Which side of `firstOf(pool:secondRan:)` came first.
    private enum SlotRaceWinner: Sendable, Equatable {
        /// The pool counted the second run as waiting.
        case secondWaits
        /// The second run's body started.
        case secondRan
    }

    /// Whichever comes first: `pool` counting one waiting caller, or `secondRan` delivering the second run's start; the
    /// other side is cancelled, so the race ends either way. `nil` only when both sides end empty.
    private static func firstOf(pool: HarnessPool, secondRan: AsyncStream<Void>) async -> SlotRaceWinner? {
        await withTaskGroup(of: SlotRaceWinner?.self) { group in
            group.addTask {
                switch await pool.untilWaiting(atLeast: 1) {
                case .reached: .secondWaits
                case .cancelled: nil
                }
            }
            group.addTask {
                for await _ in secondRan {
                    return .secondRan
                }
                return nil
            }
            let winner = await group.next() ?? nil
            group.cancelAll()
            return winner
        }
    }

    /// Every tool the fixture host serves, production's and the fixtures', has a registered case, and every case names a
    /// served tool, so a fixture added without its scenario file (or a scenario file for a tool nobody serves) fails here
    /// before the generic tests silently skip it; lint L31 checks only production's tools.
    @Test func everyServedToolHasACase() throws {
        // Arrange
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)

        // Act
        let cased = Set(GenericCases.all.map(\.tool))

        // Assert
        #expect(cased == Set(catalog.descriptors.map(\.name.rawValue)))
    }

    /// A case whose probe watches a state type the call never sets (the fixture state's call, probed for another type)
    /// is reported as an effect not seen once, so a broken probe cannot pass the generic tests.
    @Test func caseWithABrokenEffectProbeIsReported() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let broken = ToolCase(
                "fixture_room_gated", arguments: ["conversation": .room(.scratch), "gate": .literal("send_state")],
                effect: .stateEvent("app.fabric.fixture.other", in: .scratch))

            // Act
            let findings = try await kit.annotationFindings(of: broken, client: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(findings == [.effectNotSeenOnce(0)])
        }
    }

    /// A required member with no registered argument and no synthesis rule for its leaf stops the case with the tool and
    /// member named, never a guessed value.
    @Test func memberWithNoRuleStopsTheCase() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let unregistered = ToolCase("fixture_moderate")

            // Act
            let failure = await #expect(throws: CaseRunFailure.self) {
                _ = try await kit.annotationFindings(of: unregistered, client: client)
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(failure == .noSynthesisRule(tool: "fixture_moderate", member: "conversation"))
        }
    }
}

/// The generic tests' body files and generated suites as their source text declares them, read the way the compiler
/// reads them, so `GenericKitTests` checks what the generated suites run rather than what the generator meant to write.
enum GenericSuiteSource {
    /// One body file of `Generic/`: an enum whose `static func <name>(toolCase: ToolCase, era: MCPClientEra` functions
    /// the generated suites call.
    struct Body: Sendable {
        /// The file's and the enum's name.
        let name: String
        /// Its body functions, in file order.
        let functions: [String]
        /// Whether the file declares a `@Test` of its own.
        let declaresTests: Bool
    }

    /// One generated test: the body function it calls, the provider whose cases it takes and the eras it crosses.
    struct GeneratedTest: Sendable {
        /// The body it calls.
        let body: String
        /// The body function it calls.
        let function: String
        /// The provider named in its arguments.
        let provider: String
        /// The eras of its arguments.
        let eras: [MCPClientEra]
    }

    /// Why a generated suite could not be read.
    enum Failure: Error, Equatable {
        /// A `@Test` of the file is not the generated shape: arguments, signature and the one body call.
        case unreadTest(file: String)
        /// The test's own name, the function it calls and the folder's body disagree.
        case mismatchedCall(file: String, test: String)
        /// The eras of a test's arguments name an era `MCPClientEra` does not have.
        case unknownEra(file: String, era: String)
    }

    /// The body files of `folder` (`Generic/`), sorted by name: each `<Body>.swift` not named `*Tests.swift`.
    static func bodies(in folder: URL) throws -> [Body] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasSuffix(".swift") && !$0.hasSuffix("Tests.swift") }.sorted()
        return try names.map { file in
            let text = try String(contentsOf: folder.appending(path: file), encoding: .utf8)
            let functions = text.matches(of: #/(?m)^[ \t]*static[ \t]+func[ \t]+(\w+)[ \t]*\(\s*toolCase:[ \t]*ToolCase[ \t]*,\s*era:[ \t]*MCPClientEra\b/#)
                .map { String($0.output.1) }
            return Body(name: String(file.dropLast(".swift".count)), functions: functions, declaresTests: text.contains("@Test"))
        }
    }

    /// Every generated test of `folder` (`Generic/Generated/`): each `<Body>/*.swift` file's `@Test`s, each of which
    /// must take `<Provider>.toolCases` and an era list, and call `<Body>.<its own name>(toolCase: toolCase, era: era)`.
    static func generatedTests(in folder: URL) throws -> [GeneratedTest] {
        let manager = FileManager.default
        var tests: [GeneratedTest] = []
        for body in try manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted() {
            let bodyFolder = folder.appending(path: body, directoryHint: .isDirectory)
            for file in try manager.contentsOfDirectory(atPath: bodyFolder.path(percentEncoded: false)).sorted() where file.hasSuffix(".swift") {
                let text = try String(contentsOf: bodyFolder.appending(path: file), encoding: .utf8)
                let shaped = text.matches(
                    of: #/@Test\(arguments:[ ]*(\w+)\.toolCases,[ ]*\[([^\]]*)\]\)\s*func[ ]+(\w+)\(toolCase: ToolCase, era: MCPClientEra\) async throws \{[^{}]*?try await (\w+)\.(\w+)\(toolCase: toolCase, era: era\)[^{}]*\}/#)
                guard shaped.count == text.ranges(of: "@Test").count else {
                    throw Failure.unreadTest(file: "\(body)/\(file)")
                }
                for match in shaped {
                    let (_, provider, eraList, name, calledBody, calledFunction) = match.output
                    guard calledBody == body, calledFunction == name else {
                        throw Failure.mismatchedCall(file: "\(body)/\(file)", test: String(name))
                    }
                    let eras = try eraList.split(separator: ",").map { item in
                        let era = item.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "MCPClientEra", with: "")
                        guard era.hasPrefix("."), let value = MCPClientEra.allCases.first(where: { "." + String(describing: $0) == era }) else {
                            throw Failure.unknownEra(file: "\(body)/\(file)", era: era)
                        }
                        return value
                    }
                    tests.append(GeneratedTest(body: body, function: String(name), provider: String(provider), eras: eras))
                }
            }
        }
        return tests
    }
}
