import FabricCore
import FabricJSON
import Foundation
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_upload` (agent access 7, 7.7) through the production composition serving the fixture catalog, with base64
/// content (which never asks): the file is staged and prepared through the production path. Without `send_to` the run
/// submits the test-only stage kind, whose own success type the tool's outcome reads back with `result(as:)`, also after
/// the agent restarted; with `send_to` the prepared attachment is sent into the plain room, where the server holds its
/// event. The 7.7 cases over every `MCPOwner` with nio decrypting the bytes are AA-S26's (W12.7le).
@Suite(.scratchDirectory)
struct FixtureUploadToolTests {
    /// A one-pixel PNG staged without `send_to` succeeds with the stage kind's facts (a SHA-256 of 43 characters, a size,
    /// one pixel wide and high, no thumbnail since it would not be smaller), read the same after the app closed and the
    /// agent restarted.
    @Test func base64FileStagedWithoutSendToAnswersTheStageKindsSuccessAlsoAfterAnAgentRestart() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let started = try await client.callTool("fixture_upload", arguments: ["file": FixtureUploadFile.dot, "wait_seconds": 0])
            let operation = try started.member("structured").decode(String.self, at: "operation")
            try await kit.settle()
            let staged = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            try await client.disconnect()
            await client.stop()
            try await kit.quitApp()
            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: kit.lastApprovedIdentity)
            let rebuilt = try await again.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(try staged.decode(String.self, at: "state") == "succeeded")
            let outcome = try staged.member("outcome")
            #expect(try outcome.decode(String.self, at: "digest").count == 43)
            #expect(try outcome.decode(Int64.self, at: "size") > 0)
            #expect(try outcome.decode(Int64.self, at: "width") == 1)
            #expect(try outcome.decode(Int64.self, at: "height") == 1)
            #expect((try? outcome.decode(Int64.self, at: "thumbnail_size")) == nil)
            #expect((try? outcome.decode(String.self, at: "event_id")) == nil)
            #expect(try FixtureUploadFile.facts(of: rebuilt) == FixtureUploadFile.facts(of: staged))
        }
    }

    /// The PNG with `send_to` the plain room succeeds with the event of its message, which bob reads at the server as an
    /// image named after the file.
    @Test func sendToDeliversTheAttachmentEventToThePlainRoomAtTheServer() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom

            // Act
            let started = try await client.callTool(
                "fixture_upload", arguments: ["file": FixtureUploadFile.dot, "send_to": .string(room.rawValue), "wait_seconds": 0])
            let operation = try started.member("structured").decode(String.self, at: "operation")
            try await kit.settle()
            let sent = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            let images = try await kit.rig.messages(in: room, as: kit.world.bob).filter { $0.body == "dot.png" }.map(\.event)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try sent.decode(String.self, at: "state") == "succeeded")
            #expect(try sent.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(try [sent.member("outcome").decode(String.self, at: "event_id")] == images)
        }
    }

    /// A program's file goes through the same location check as the composer's (ES 1.5.7, AA 7.7): an MPEG-4 video whose
    /// `©xyz` holds a position is refused with `file_not_prepared` (the agent cannot export it without its location),
    /// and the same video without it is staged.
    @Test func videoWithALocationIsRefusedAndOneWithoutIsStaged() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let located = ToolCallAnswer(
                try await client.callTool("fixture_upload", arguments: ["file": FixtureUploadFile.movie(location: true), "wait_seconds": 0]))
            let clean = try await client.callTool("fixture_upload", arguments: ["file": FixtureUploadFile.movie(location: false), "wait_seconds": 0])
            let operation = try clean.member("structured").decode(String.self, at: "operation")
            try await kit.settle()
            let staged = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(located == ToolCallAnswer(isError: true, leadingCode: "file_not_prepared"))
            #expect(try staged.decode(String.self, at: "state") == "succeeded")
        }
    }
}

/// What the generic tests need to call `fixture_upload` (agent access 17.4): a one-pixel PNG as base64, staged only,
/// which sends nothing to the server.
extension FixtureUploadToolTests: ToolCaseProvider {
    /// The case.
    static let toolCase = ToolCase("fixture_upload", arguments: ["file": .literal(FixtureUploadFile.dot)])
}

/// The file `fixture_upload`'s scenarios stage.
enum FixtureUploadFile {
    /// A one-pixel PNG named `dot.png`, as base64 content.
    static let dot: JSONValue = [
        "base64": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", "name": "dot.png",
        "mime_type": "image/png",
    ]

    /// An MPEG-4 file named `clip.mp4`, its `udta/©xyz` holding a position when `location`, as base64 content.
    static func movie(location: Bool) -> JSONValue {
        func box(_ type: [UInt8], _ content: [UInt8]) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: (content.count + 8) >> $0) } + type + content
        }
        let position = Array("+51.4780+013.4092+432.100/".utf8)
        let udta = location ? box([0xA9, 0x78, 0x79, 0x7A], [0, UInt8(position.count), 0x15, 0xC7] + position) : []
        let bytes = box(Array("ftyp".utf8), Array("mp42".utf8) + [0, 0, 0, 0] + Array("mp42".utf8)) + box(Array("moov".utf8), box(Array("udta".utf8), udta))
        return ["base64": .string(Data(bytes).base64EncodedString()), "name": "clip.mp4", "mime_type": "video/mp4"]
    }

    /// The staged facts of a report's outcome, as one line.
    static func facts(of report: JSONView) throws -> String {
        let outcome = try report.member("outcome")
        return [
            try outcome.decode(String.self, at: "digest"), String(try outcome.decode(Int64.self, at: "size")),
            String(try outcome.decode(Int64.self, at: "width")), String(try outcome.decode(Int64.self, at: "height")),
        ].joined(separator: " ")
    }
}
