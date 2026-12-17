import FabricTestScratchTesting
import Foundation
import Testing

/// Only the driver's Accessibility setup and the probe's notification setup may request permissions.
/// Tests may parse the options and check the instructions without launching either setup.
/// The scripts, the driver and its tests, the probe and the platform checks that start them select this test when they
/// change (scripts/test-runtime-edges.txt).
@Suite(.scratchDirectory)
struct PermissionRequestOptionTests {
    /// Every line of the work tree that names an option lies in the driver or in prose, or is one of the exact lines
    /// allowed; and every allowed line still exists, so the list never names a line that is gone.
    @Test func onlyTheDriverProseAndTheListedLinesNameAPermissionRequestOption() async throws {
        let root = Tooling.repositoryRoot
        let files = try await RepositoryFiles.tracked()

        var naming: [String: [String]] = [:]
        for path in files {
            guard let text = try? String(contentsOf: root.appending(path: path), encoding: .utf8) else {
                continue
            }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let found = lines.filter { line in PermissionRequestOption.all.contains { line.contains($0) } }
            if !found.isEmpty {
                naming[path] = found
            }
        }
        let refused = naming.flatMap { path, lines in lines.filter { !PermissionRequestOption.mayName(path, line: $0) }.map { "\(path): \($0)" } }
        let stale = PermissionRequestOption.lines.flatMap { path, lines in lines.subtracting(naming[path] ?? []).map { "\(path): \($0)" } }

        #expect(refused.sorted() == [])
        #expect(stale.sorted() == [])
        #expect(naming["Sources/FabricTestDriver/Launch/DriverProcess.swift"] != nil)
    }
}

/// The options and the places that may name them.
enum PermissionRequestOption {
    /// The options that ask macOS for a grant: the driver's and the probe's notification request.
    static let all = ["--request-" + "screen-recording", "--request-" + "accessibility", "request-" + "notifications"]

    /// The folder whose files may name an option: the driver, which parses the Accessibility option.
    static let folder = "Sources/FabricTestDriver/"

    /// The exact lines, trimmed, outside the driver and prose that may name an option, by file: the probe's one-shot
    /// name, the driver's parse tests and the tests of the owner's instruction texts.
    static let lines: [String: Set<String>] = [
        "Sources/FabricPlatformProbe/Launch/ProbeInvocation.swift": [
            #"case requestNotifications = "request-"# + #"notifications""#,
        ],
        "Tests/FabricTestDriverTests/DriverStatusTests.swift": [
            #"let accessibility = try DriverInvocation.parse([program, "--request-"# + #"accessibility"])"#,
            #"let mixed = Result { () throws(DriverArgumentError) in try DriverInvocation.parse([program, "--request-"#
                + #"accessibility", "--channel", "/Users/someone/channel"]) }"#,
            #"#expect(accessibility.contains("Device Control and Data Access") && accessibility.contains("--request-"#
                + #"accessibility") && accessibility.contains(bundle))"#,
            #"#expect(accessibility.range(of: "--request-"# + #"accessibility")?.lowerBound ?? accessibility.endIndex < "#
                + #"(accessibility.range(of: "Device Control")?.lowerBound ?? accessibility.startIndex))"#,
        ],
    ]

    /// Whether `line` of `path` may name an option: a line of the driver, of prose (docs/, Markdown, text lists), or one
    /// `lines` lists.
    static func mayName(_ path: String, line: String) -> Bool {
        let prose = path.hasPrefix("docs/") || path.hasSuffix(".md") || path.hasSuffix(".txt")
        return path.hasPrefix(folder) || prose || lines[path]?.contains(line) == true
    }
}
