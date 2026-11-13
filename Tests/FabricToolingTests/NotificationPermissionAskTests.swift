import FabricTestScratchTesting
import Foundation
import Testing

/// The notification permission prompt is raised only where the rule allows it: the presenter of both roles asks only through `NotificationPermission.request()`, which a
/// suite bundle answers from the permission as it stands (FabricPlatformTests' `NotificationMappingTests`), the
/// platform probe's request is the owner's setup command, and the permission self-test's request runs only for
/// `--self-test request-notification-permission` in a suite bundle on a data root of its own, which the acceptance
/// runner starts only for `scripts/acceptance.sh --request-notification-permission`, the owner's one grant to the
/// notification test identity. A presenter that asked the center itself would raise the prompt in a suite bundle, and
/// no process of a test run can build one, so this reading of the code guards the wiring.
@Suite(.scratchDirectory)
struct NotificationPermissionAskTests {
    /// Every code line of Sources/ (comments left out) that asks UserNotifications for the permission, or asks a
    /// permission center, is one of the listed lines, and each listed line is still there; the presenter's
    /// `requestAuthorization()` is `NotificationPermission.request()` and nothing else.
    @Test func thePresenterAsksOnlyThroughItsPermission() async throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let sources = try await RepositoryFiles.tracked().filter { $0.hasPrefix("Sources/") && $0.hasSuffix(".swift") }
        let presenter = try Self.codeLines(of: root.appending(path: "Sources/FabricPlatform/Notifications/UserNotificationPresenter.swift"))

        // Act
        var asking: [String: [String]] = [:]
        for path in sources {
            let lines = try Self.codeLines(of: root.appending(path: path)).filter { line in NotificationPermissionAsk.calls.contains { line.contains($0) } }
            if !lines.isEmpty {
                asking[path] = lines
            }
        }
        let request = presenter.firstIndex(of: "package func requestAuthorization() async -> AuthorizationRequestOutcome {")
        let body = request.map { Array(presenter[($0 + 1)...].prefix(2)) }

        // Assert
        #expect(asking == NotificationPermissionAsk.lines)
        #expect(body == ["await permission.request()", "}"])
    }

    /// The trimmed lines of `file` that are code, not comments.
    static func codeLines(of file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("//") }
    }
}

/// The calls that ask for the notification permission, and the lines that may make them.
enum NotificationPermissionAsk {
    /// UserNotifications' request, and a permission center's.
    static let calls = ["requestAuthorization(options:", ".ask(for:"]

    /// The lines, by file: `NotificationPermission.request()` asking its center in the shipping app, `CenterPermission`
    /// asking the bundle's center, the platform probe's request, which only the owner's setup command starts
    /// (`PermissionRequestOptionTests`), and the permission self-test's request (AppLaunchOptionsTests'
    /// `onlyASuiteBundleOnItsOwnDataRootReadsThePermissionSelfTests`, SelfTestTests'
    /// `onlyTheRequestSelfTestAsksForTheNotificationPermission`).
    static let lines: [String: [String]] = [
        "Sources/FabricPlatform/Notifications/NotificationPermissionCheck.swift": [
            "await CenterPermission(center).ask(for: NotificationSounds.silent.authorizationOptions)"
        ],
        "Sources/FabricPlatform/Notifications/UserNotificationPresenter.swift": [
            "return await center.ask(for: sounds.authorizationOptions)",
            "center.requestAuthorization(options: options) { granted, error in",
        ],
        "Sources/FabricPlatformProbe/Probes/NotificationProbe.swift": [
            "UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in"
        ],
    ]
}
