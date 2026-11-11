import FabricTestScratchTesting
import Foundation
import Testing

/// The glass checks never change a system-wide setting or drive System Settings (DESIGN.md 2.9.11; product owner
/// 2026-11-09, the owner works at this Mac): they measure the Mac's current state on screen and take the other
/// accessibility forms from the probe shell's own overrides. No code line of the checks or of the probe shell asks the
/// driver to change, restore or answer anything, opens System Settings or writes a system default. The checks are
/// opt-in and never run by default, so this reading of their code is what guards the rule in every run.
@Suite(.scratchDirectory)
struct GlassCheckSettingsTests {
    /// Every code line (comments left out) of `Tests/Platform/Glass/` and of the glass probe shell is free of the calls
    /// that change the Mac's settings.
    @Test func glassChecksAndTheirShellNeverChangeTheMacsSettings() throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let folder = root.appending(path: "Tests/Platform/Glass", directoryHint: .isDirectory)
        let checks = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasSuffix(".swift") }
            .map { "Tests/Platform/Glass/\($0)" }
        let files = checks.sorted() + ["Sources/FabricPlatformProbe/Roles/GlassShellRole.swift"]

        // Act
        var changing: [String] = []
        for path in files {
            let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if !code.hasPrefix("//"), let call = GlassSettingCalls.forbidden.first(where: { code.contains($0) }) {
                    changing.append("\(path):\(index + 1): \(call)")
                }
            }
        }

        // Assert
        #expect(checks.contains("Tests/Platform/Glass/GlassShellChecks.swift"))
        #expect(changing == [])
    }
}

/// The calls that change the Mac's settings or drive System Settings.
enum GlassSettingCalls {
    /// The driver's setting changes, its restore and its prompt answers; a write of a default; System Settings opened.
    static let forbidden = [
        "driver.change(", ".change(.", ".restoreAll", "answerPermissionPrompt", "UserDefaults.standard.set", "setPersistentDomain",
        "CFPreferencesSet", "x-apple.systempreferences", "NSWorkspace.shared.open(",
    ]
}
