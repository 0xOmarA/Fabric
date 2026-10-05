import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Secret and user-text wrappers print nothing (backbone 7.3, F14; C63).
struct WrapperTests {
    /// A value that carries a wrapper the way an error or enum payload would.
    private enum Carrier: Error {
        /// A credential payload.
        case credential(AccessToken)
        /// A user-text payload.
        case text(UserText)
    }

    /// Every indirect way a value can turn into text: description, interpolation, debug description,
    /// `dump`, and nesting inside an array and an enum payload.
    private func renderings(_ value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped, "\([value])"]
    }

    /// The `-package-name` SwiftPM gives the modules of the package checked out at `root`: the package
    /// identity (the lower-cased folder name) made a C99 extended identifier, every character that cannot
    /// appear in one becoming `_` and a leading digit too. A checkout named `verify-copy` builds its
    /// modules with `verify_copy`, so passing the folder name unchanged would hide every `package` type
    /// from the snippets.
    private func swiftPMPackageName(ofCheckoutAt root: URL) -> String {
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

    /// Weaker oracle: Swift's own printing paths (`String(describing:)`, interpolation, `dump`, reflection)
    /// are the counterpart; a marker secret must appear in none of them (C63).
    @Test func wrappersPrintNothing() throws {
        // Arrange
        let marker = "s3cr3t-marker-7f2c"
        let values: [Any] = [
            AccessToken(marker), RefreshToken(marker), OAuthClientSecret(marker), Passphrase(marker), RecoveryKeyText(marker),
            UserText(marker), SecretBytes(Array(marker.utf8)), Carrier.credential(AccessToken(marker)), Carrier.text(UserText(marker)),
        ]

        // Act
        let rendered = values.flatMap(renderings)

        // Assert
        #expect(rendered.count == 45)
        #expect(rendered.allSatisfy { !$0.contains(marker) })
        #expect(rendered.allSatisfy { !$0.contains(Array(marker.utf8).map(String.init).joined(separator: ", ")) })
        #expect(String(describing: AccessToken(marker)).contains("AccessToken"))
    }

    /// The allowlisted reveal accessors (lint L5) return exactly the wrapped value, so code that legitimately
    /// needs the secret gets it unchanged.
    @Test func revealAccessorsReturnTheWrappedValueOnly() throws {
        // Arrange
        let bytes: [UInt8] = [1, 2, 3, 250]
        let secret = SecretBytes(bytes)

        // Act
        let revealed = secret.withSecretBytes { $0 }
        let text = UserText("hello").revealForDisplay()
        let header = AccessToken("token").revealForAuthorizationHeader()

        // Assert
        #expect(revealed == bytes)
        #expect(secret.count == 4)
        #expect(text == "hello")
        #expect(header == "token")
    }

    /// Part of BB-A17: runs `scripts/check-unloggable.sh` over the FabricCore wrappers against the modules of
    /// this test build, so no second SwiftPM build is started while the test runs.
    @Test(.scratchDirectory) func everyCoreWrapperFailsToCompileInALogger() throws {
        // Arrange
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let arguments = ProcessInfo.processInfo.arguments
        let testBinary = arguments.firstIndex(of: "--test-bundle-path").map { URL(filePath: arguments[$0 + 1]) }
        let bundle = testBinary.flatMap { binary in
            sequence(first: binary) { $0.deletingLastPathComponent() }.prefix(6).first { $0.pathExtension == "xctest" }
        }
        let modules = bundle?.deletingLastPathComponent() ?? root.appending(path: ".build/debug", directoryHint: .isDirectory)
        let scratch = try TestScratch.newFolder(named: "unloggable")
        let table = scratch.appending(path: "table.txt")
        try "FabricCore AccessToken RefreshToken OAuthClientSecret SecretBytes Passphrase RecoveryKeyText UserText\n"
            .write(to: table, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = root.appending(path: "scripts/check-unloggable.sh")
        process.arguments = [
            "--table", table.path(percentEncoded: false), "--modules-dir",
            modules.path(percentEncoded: false), "--package-name", swiftPMPackageName(ofCheckoutAt: root),
        ]
        // The script makes its work folder under TMPDIR, so the child gets one inside the scope; a killed or
        // timed-out run then leaves nothing in the per-user temporary folder.
        let childTemporary = try TestScratch.newFolder(named: "unloggable-tmp")
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": childTemporary.path(percentEncoded: false)]) { _, new in new }
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice

        // Act
        try process.run()
        let report = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        // Assert
        #expect(process.terminationStatus == 0, "\(report)")
        for wrapper in ["AccessToken", "RefreshToken", "OAuthClientSecret", "SecretBytes", "Passphrase", "RecoveryKeyText", "UserText"] {
            #expect(report.contains("FabricCore.\(wrapper) is unloggable"))
        }
    }
}
