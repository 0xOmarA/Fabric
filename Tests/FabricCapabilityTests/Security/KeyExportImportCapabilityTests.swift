import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Export Keys… and Import Keys… in Settings › Privacy & Security, through the app as it ships against real tuwunel
/// (`end_to_end_encryption.md` "Key exports"). matrix-nio stands between the two Macs: its importer
/// (`Olm.import_keys_static`) must read what Fabric exported, and what Fabric imports is written by nio's exporter
/// (`Olm.export_keys_static`), so neither file is read only by the code that wrote it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyExportImportCapabilityTests {
    /// Alice's first Mac reads Bob's message and exports its keys; nio imports that file and writes the sessions again
    /// with its own exporter; a Mac Alice signs in on afterwards cannot read the message until it imports nio's file,
    /// and then shows Bob's words.
    @Test func keysExportedByOneMacAndRewrittenByNioOpenTheMessageOnAnother() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let first = try await scenario.launchApp()
            _ = try await first.signIn(alice)
            try await first.open(room)
            try await bob.sync()
            let sent = try await bob.sendText("The plan, before the new Mac", to: room)
            try await first.settle("Bob's message readable on the first Mac") {
                (try? first.shownMessages().contains { $0.event == sent }) == true
            }
            let folder = try await HarnessPool.shared.allocateDirectory(suite: "key-export")
            let fabricExport = folder.appending(path: "fabric-room-keys.txt", directoryHint: .notDirectory)
            let nioExport = folder.appending(path: "nio-room-keys.txt", directoryHint: .notDirectory)
            let passphrase = "correct horse battery staple"

            // Act
            let exported = try await first.perform(.exportKeys(destination: fabricExport, passphrase: Passphrase(passphrase)))
            let nio = try await NioKeyFiles.start(in: folder)
            let rewritten: JSONView
            do {
                rewritten = try await nio.send(
                    "import_keys",
                    [
                        "path": .string(fabricExport.path(percentEncoded: false)), "passphrase": .string(passphrase),
                        "export_path": .string(nioExport.path(percentEncoded: false)), "rounds": 10_000,
                    ])
            } catch {
                await nio.stop()
                throw error
            }
            await nio.stop()
            let second = try await scenario.launchApp()
            _ = try await second.signIn(alice)
            try await second.open(room)
            try await second.settle("Bob's message unreadable on the new Mac") { (try? second.shownUndecryptable().contains(sent)) == true }
            let imported = try await second.perform(.importKeys(source: nioExport, passphrase: Passphrase(passphrase)))
            try await second.settle("Bob's message readable on the new Mac") {
                (try? second.shownMessages().contains { $0.event == sent }) == true
            }

            // Assert
            #expect(exported.succeeded)
            #expect(try rewritten.member("accepted").bool())
            #expect(try rewritten.decode(Int64.self, at: "count") >= 1)
            #expect(imported.succeeded)
            #expect(try second.shownMessages().first { $0.event == sent }?.text == "The plan, before the new Mac")
        }
    }
}

/// matrix-nio's key export reader and writer (`Tests/Peers/EI/nio_e2ee.py`), one process per test.
enum NioKeyFiles {
    /// Starts the driver, its log in `folder`.
    static func start(in folder: URL) async throws -> JSONLinePeer {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "EI/nio_e2ee.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "nio_e2ee", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: folder.appending(path: "nio_e2ee.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        return JSONLinePeer(process: process)
    }
}
