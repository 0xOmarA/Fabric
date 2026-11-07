import FabricAPI
import FabricAccount
@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Dispatch step 11 over in-process doubles (agent access 5.9, 7.7; AA-T10's step and file legs, AA-T8's `FileInput`
/// leg): a refused location leaves steps 12 to 16 unrun and stores and submits nothing; a path reaches `readFile` only
/// after the location check and an allowed `file_from_this_mac` step; the `upload` charge is the file's size, taken at
/// step 11; base64 over its cap is `too_large` before decoding; a staged file the plan did not take is deleted at the
/// end of the call.
@Suite(.scratchDirectory)
struct FileIntakeTests {
    /// A server with the upload probe for alice, whose grant asks before files as `files` says.
    private static func server(_ world: CommandWorld, files: FileStepPolicy = .askEachTime) throws -> AccessServer {
        let grant = AccessGrant(
            client: AccessWorld.client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend,
            consentedClasses: Set(ActionClass.allCases), generation: 1, files: files)
        world.steps.grants.grant(grant)
        return world.server(
            try AccessCatalog { UploadProbe.self }, standings: ["approved": AccessWorld.approved([grant])], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The arguments of an upload of the file at `path`, taken by the plan when `take` is true.
    private static func path(_ path: String, take: Bool = true) -> String {
        #"{"file":{"path":"\#(path)"},"take":\#(take),"wait_seconds":0}"#
    }

    /// The arguments of an upload of `base64`.
    private static func base64(_ text: String, take: Bool = true) -> String {
        #"{"file":{"base64":"\#(text)"},"take":\#(take),"wait_seconds":0}"#
    }

    /// A path in a refused location is `file_not_allowed` after the stat alone: no charge, no step, no read, no begin,
    /// no body, no index row and no submission.
    @Test func refusedLocationLeavesTheLaterStepsUnrun() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.files.bridge.put(Data("key".utf8), at: "/Users/alice/.ssh/id_ed25519")

        // Act
        let outcome = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/.ssh/id_ed25519")), for: AccessWorld.peer())
        }

        // Assert
        #expect(outcome.errorCode == "file_not_allowed")
        #expect(outcome.errorMember("rule") == "hidden")
        #expect(world.trace.all.filter { !$0.hasPrefix("facts") && !$0.hasPrefix("room") } == ["statFile"])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A path whose resolved location is refused (an ordinary-looking path whose folder link resolves into
    /// `~/Library`) is judged by where the bytes really are.
    @Test func resolvedPathDecidesTheLocation() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.files.bridge.put(Data("db".utf8), at: "/Users/alice/Documents/link/chat.db", resolved: "/Users/alice/Library/Messages/chat.db")

        // Act
        let outcome = await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/link/chat.db")), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "file_not_allowed")
        #expect(outcome.errorMember("rule") == "library")
        await world.finish()
    }

    /// An ordinary path is stat-ed, charged with its size and asks the `file_from_this_mac` step, with nothing read;
    /// once the step is allowed, the repeated call reads the file through the bridge and submits under the step's
    /// command.
    @Test func pathIsReadOnlyAfterTheLocationCheckAndAnAllowedStep() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.files.bridge.put(Data("hello".utf8), at: "/Users/alice/Documents/a.txt")

        // Act
        let waiting = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/a.txt"), line: 1), for: AccessWorld.peer())
        }
        let beforeAllow = world.trace.all
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row.id, .allowed)
        let sent = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/a.txt"), line: 2), for: AccessWorld.peer())
        }
        let afterAllow = Array(world.trace.all.dropFirst(beforeAllow.count))

        // Assert
        #expect(waiting.state == "waiting")
        #expect(row.kind == .fileFromThisMac)
        #expect(beforeAllow.filter { $0 == "readFile" || $0 == "body" || $0.hasPrefix("submit") }.isEmpty)
        #expect(beforeAllow.filter { $0 == "statFile" || $0.hasPrefix("quota") || $0.hasPrefix("step") } == ["statFile", "quota 5", "step file_from_this_mac"])
        #expect(afterAllow.filter { $0 == "readFile" || $0 == "body" || $0.hasPrefix("submit") } == ["readFile", "body", "submit test.probe"])
        #expect(sent.state == "queued")
        #expect(world.alice.submitted.map(\.id) == [row.command])
        await world.finish()
    }

    /// A file changed after its step was allowed has another identity, so the repeated call asks again with a new step
    /// and reads nothing.
    @Test func changedFileAsksAgain() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.files.bridge.put(Data("hello".utf8), at: "/Users/alice/Documents/a.txt")
        _ = await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/a.txt"), line: 1), for: AccessWorld.peer())
        world.steps.answers.answer(try #require(await world.steps.store.all.first).id, .allowed)
        world.files.bridge.put(Data("hello, changed".utf8), at: "/Users/alice/Documents/a.txt", modified: 1_700_000_100)

        // Act
        let outcome = await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/a.txt"), line: 2), for: AccessWorld.peer())

        // Assert
        #expect(outcome.state == "waiting")
        #expect(await world.steps.store.all.count == 2)
        #expect(world.trace.entries(startingWith: "readFile").isEmpty)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// With "Ask before sending files" off, an ordinary path is read at once, with no step.
    @Test func pathIsReadAtOnceWhenTheGrantDoesNotAsk() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, files: .sendWithoutAsking)
        world.files.bridge.put(Data("hello".utf8), at: "/Users/alice/Documents/a.txt")

        // Act
        let outcome = await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/a.txt")), for: AccessWorld.peer())

        // Assert
        #expect(outcome.state == "queued")
        #expect(await world.steps.store.all.isEmpty)
        #expect(world.trace.entries(startingWith: "readFile").count == 1)
        await world.finish()
    }

    /// AA-T12's file-transfer edge (12.2: one per connection): while one file is read on a connection, a second file on
    /// that connection is `busy`, retryable, with nothing charged or read, and one on another connection is read; once
    /// the first transfer ends, the connection reads again.
    @Test func secondFileTransferOnAConnectionIsBusy() async throws {
        // Arrange
        let key: Int64 = 9_101
        let world = CommandWorld()
        let server = try Self.server(world, files: .sendWithoutAsking)
        world.files.bridge.put(Data("held".utf8), at: "/Users/alice/Documents/held.txt")
        world.files.bridge.put(Data("other".utf8), at: "/Users/alice/Documents/other.txt")
        world.files.bridge.hold("/Users/alice/Documents/held.txt", under: key)
        let held = try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/held.txt"), line: 1)
        let first = Task { await server.callTool(held, for: AccessWorld.peer(connection: 1)) }
        await CallLatches.shared.held(1, under: key)
        let chargesWhileHeld = world.files.quota.charges

        // Act
        let second = await server.callTool(try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/other.txt"), line: 2), for: AccessWorld.peer(connection: 1))
        let chargesAfterBusy = world.files.quota.charges
        let readsAfterBusy = world.trace.entries(startingWith: "readFile").count
        let elsewhere = await server.callTool(
            try AccessWorld.call("upload_probe", Self.path("/Users/alice/Documents/other.txt"), line: 3), for: AccessWorld.peer(connection: 2))
        await CallLatches.shared.release(key)
        let firstOutcome = await first.value

        // Assert
        #expect(second.errorCode == "busy")
        #expect(second.errorMember("retryable") == .bool(true))
        #expect(chargesAfterBusy == chargesWhileHeld)
        #expect(readsAfterBusy == 1)
        #expect(elsewhere.state == "queued")
        #expect(firstOutcome.state == "queued")
        await world.finish()
    }

    /// AA-T12's file-transfer edges at the bound itself (12.2: one per connection, two per process): a connection's
    /// first transfer runs and its second is `busy`; a second connection's transfer runs; a third connection's is
    /// `busy` while two run; once one ends a transfer runs again, and none is held after both end.
    @Test func fileTransfersRefuseAtTheirBounds() async throws {
        // Arrange
        let key: Int64 = 9_102
        let slots = FileTransferSlots()
        let running = [1, 2].map { connection in
            Task {
                try await slots.during(connection) { () throws(ToolError) in
                    await CallLatches.shared.arrive(key)
                }
            }
        }
        await CallLatches.shared.held(2, under: key)

        // Act
        let sameConnection = await EventHubTests.attempt { () throws(ToolError) in try await slots.during(1) { () throws(ToolError) in 1 } }
        let thirdConnection = await EventHubTests.attempt { () throws(ToolError) in try await slots.during(3) { () throws(ToolError) in 3 } }
        let countAtTheBound = slots.count
        await CallLatches.shared.release(key)
        for task in running {
            try await task.value
        }
        let afterwards = await EventHubTests.attempt { () throws(ToolError) in try await slots.during(3) { () throws(ToolError) in 3 } }

        // Assert
        #expect(sameConnection.failure?.code == "busy")
        #expect(thirdConnection.failure?.code == "busy")
        #expect(countAtTheBound == AccessLimits.fileTransfersPerProcess)
        #expect((try? afterwards.get()) == 3)
        #expect(slots.count == 0)
    }

    /// Base64 content is charged with its decoded size at step 11, never asks, and is staged as ciphertext.
    @Test func base64IsChargedWithItsSizeAndNeverAsks() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let bytes = Data(repeating: 0x41, count: 1_000)

        // Act
        let outcome = await server.callTool(try AccessWorld.call("upload_probe", Self.base64(bytes.base64EncodedString())), for: AccessWorld.peer())

        // Assert
        #expect(outcome.state == "queued")
        #expect(world.files.quota.charges == [1_000])
        #expect(await world.steps.store.all.isEmpty)
        #expect(world.files.staging.stagedFiles(of: AccessWorld.aliceKey).count == 1)
        await world.finish()
    }

    /// Base64 text over 4 MiB of characters is `too_large` at step 11 before anything is decoded, charged or staged:
    /// the text past the cap is not even valid base64, which a decode would refuse as `invalid_argument`. The value is
    /// handed to step 11 already parsed, as the pipeline hands it over, so the case never parses 4 MiB of JSON.
    @Test func base64OverItsCapIsTooLargeBeforeDecoding() async throws {
        // Arrange
        let world = CommandWorld()
        let grant = AccessGrant(
            client: AccessWorld.client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend,
            consentedClasses: Set(ActionClass.allCases), generation: 1, files: .askEachTime)
        let text = String(decoding: [UInt8](repeating: UInt8(ascii: "A"), count: FileInput.maximumBase64Characters) + Array("!!!!".utf8), as: UTF8.self)
        let field = FileField(name: "file", input: FileInput(source: .base64(text), name: nil, mimeType: nil))
        let call = FileIntakeCall(
            client: AccessWorld.client, clientName: "Test Client", grant: grant, tool: UploadProbe.name, actionClass: UploadProbe.actionClass, room: nil, connection: 1,
            wait: .zero)

        // Act
        let refusal: ToolError?
        do {
            _ = try await FileIntakeStep.run([field], call: call, gateway: world.gateway, services: world.files.services)
            refusal = nil
        } catch {
            refusal = error
        }

        // Assert
        #expect(refusal == .tooLarge(bytes: FileIntakeStep.maximumBase64Bytes))
        #expect(world.files.quota.charges.isEmpty)
        #expect(world.files.staging.stagedFiles(of: AccessWorld.aliceKey).isEmpty)
        await world.finish()
    }

    /// A staged file the plan did not take is deleted at the end of the call; one it took stays for its command.
    @Test(arguments: [false, true])
    func stagedFileThePlanDidNotTakeIsReleased(take: Bool) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        _ = await server.callTool(try AccessWorld.call("upload_probe", Self.base64(Data("hi".utf8).base64EncodedString(), take: take)), for: AccessWorld.peer())

        // Assert
        #expect(world.files.staging.stagedFiles(of: AccessWorld.aliceKey).count == (take ? 1 : 0))
        await world.finish()
    }

    /// The catalog refuses a `FileInput` field in a tool whose class takes no files (a `membership` tool) and builds a
    /// `converse` tool with one.
    @Test func fileInputNeedsAClassThatTakesFiles() throws {
        // Arrange
        let refusing: () throws(CatalogFailure) -> AccessCatalog = { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(MembershipUpload.self)]) }

        // Act
        let refused: CatalogFailure?
        do {
            _ = try refusing()
            refused = nil
        } catch {
            refused = error
        }
        let built = try AccessCatalog { UploadProbe.self }

        // Assert
        #expect(refused == .fileInputWithoutFiles("membership_upload"))
        #expect(built.tool(named: "upload_probe") != nil)
    }
}
