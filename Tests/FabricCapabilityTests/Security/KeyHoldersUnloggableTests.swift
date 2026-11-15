import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Every type of the shipped modules that holds a key, a token or another secret fails to compile in a log line (backbone
/// 7.3, BB-A17, F14), and the list of those types is taken from the code, not kept by hand: `scripts/check-unloggable.sh`
/// reads the symbol graphs this test build wrote (`scripts/lib/secret-holders.jq`), finds every type with a stored
/// member or enum case that names `SecretBytes`, a FabricCore secret wrapper, a CryptoKit private or symmetric key, or
/// another such type, and checks each with the real compiler against this build's modules through `os.Logger` and the
/// `Log` facade. A private or generic type, which no snippet can name, must declare no printable conformance.
///
/// It lives in FabricCapabilityTests because this target links every shipped module (both roles, the interface, agent
/// access, calls), so each holder's module is in the build the snippets import. A suite of its own, `process` class
/// (scripts/test-classes.txt): its cost is the child's `swiftc -typecheck`.
@Suite(.scratchDirectory) struct KeyHoldersUnloggableTests {
    /// The checkout this test file belongs to.
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The `-package-name` SwiftPM gives the modules of the package checked out at `root`: the lower-cased folder name
    /// made a C99 extended identifier, every character that cannot appear in one becoming `_` and a leading digit too.
    private static func swiftPMPackageName(ofCheckoutAt root: URL) -> String {
        let identity = root.lastPathComponent.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars
        let mangled = String(
            String.UnicodeScalarView(
                identity.map { scalar in
                    switch scalar {
                    case "a"..."z", "A"..."Z", "0"..."9", "_": scalar
                    case _ where !scalar.isASCII && scalar.properties.isAlphabetic: scalar
                    default: "_"
                    }
                }))
        guard let first = mangled.first, first.isWholeNumber else {
            return mangled
        }
        return "_" + mangled.dropFirst()
    }

    /// Runs `process` to its end without holding a thread of the cooperative pool: its termination handler resumes
    /// the test.
    private static func runToEnd(_ process: Process) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    /// The script with no table: every holder the graphs show is unloggable, and the holders include the keys the
    /// first audit found unchecked (the store's derived key and the Keychain's sealing item, an outbound Megolm session
    /// as stored and as made, the identity keys' private material, the backup and secret-storage keys, the recovery
    /// key's text, the tokens), so a graph that lost them, or a derivation that stopped following stored members, fails
    /// here and not silently.
    @Test func everyTypeHoldingAKeyFailsToCompileInALogger() async throws {
        // Arrange
        let arguments = ProcessInfo.processInfo.arguments
        let testBinary = arguments.firstIndex(of: "--test-bundle-path").map { URL(filePath: arguments[$0 + 1]) }
        let bundle = testBinary.flatMap { binary in
            sequence(first: binary) { $0.deletingLastPathComponent() }.prefix(6).first { $0.pathExtension == "xctest" }
        }
        let modules = bundle?.deletingLastPathComponent() ?? Self.root.appending(path: ".build/debug", directoryHint: .isDirectory)
        let scratch = try TestScratch.newFolder(named: "key-holders")
        let reportFile = scratch.appending(path: "report.txt")
        try Data().write(to: reportFile)
        let process = Process()
        process.executableURL = Self.root.appending(path: "scripts/check-unloggable.sh")
        process.arguments = [
            "--symbol-graphs", Self.root.appending(path: ".build/symbolgraphs").path(percentEncoded: false),
            "--modules-dir", modules.path(percentEncoded: false), "--package-name", Self.swiftPMPackageName(ofCheckoutAt: Self.root),
        ]
        let childTemporary = try TestScratch.newFolder(named: "key-holders-tmp")
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": childTemporary.path(percentEncoded: false)]) { _, new in new }
        let reportHandle = try FileHandle(forWritingTo: reportFile)
        process.standardError = reportHandle
        process.standardOutput = FileHandle.nullDevice

        // Act
        try await Self.runToEnd(process)
        try reportHandle.close()
        let report = try String(contentsOf: reportFile, encoding: .utf8)
        let failures = report.split(separator: "\n").filter { line in
            !line.hasSuffix(" is unloggable") && !line.contains(" is unloggable (") && !line.contains("logs only its class name")
                && !line.contains(" types hold a secret (") && !line.contains("does not compile in a .public interpolation")
        }

        // Assert
        #expect(process.terminationStatus == 0, "\(failures.prefix(20).joined(separator: "\n"))")
        #expect(failures.isEmpty, "\(failures.prefix(20).joined(separator: "\n"))")
        let expected = [
            "FabricCore.SecretBytes", "FabricCore.AccessToken", "FabricCore.RefreshToken", "FabricCore.IdentityAccessToken",
            "FabricCore.RecoveryKeyText", "FabricCore.Passphrase", "FabricStore.DerivedKey", "FabricAccount.SealingItem",
            "FabricAccount.CreatedSealingKey", "FabricE2EE.StoredOutboundSession", "FabricE2EE.NewOutboundSession",
            "FabricE2EE.StoredInboundSession", "FabricE2EE.PrivateKeyMaterial", "FabricE2EE.StoredOlmAccount",
            "FabricE2EE.UnlockedSecretStorageKey", "FabricE2EE.FlowSecrets", "FabricCrypto.MegolmSessionKey",
            "FabricCrypto.Ed25519PrivateKey", "FabricCrypto.Curve25519PrivateKey", "FabricCrypto.BackupPrivateKey",
            "FabricCrypto.SecretStorageKey", "FabricCrypto.OlmAccountSecrets",
        ]
        for type in expected {
            #expect(report.contains("check-unloggable: \(type) is unloggable"), "\(type) was not found holding a secret or not checked")
        }
    }
}
