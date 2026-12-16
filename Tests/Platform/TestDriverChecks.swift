import FabricTestChannel
import FabricTestScratchTesting
import Foundation
import Testing

/// `FabricTestDriver` itself (PN 4.2; ES 1.13.7): its signature, its channel and the parts that work without the
/// Accessibility grant. These checks show no prompt and change no setting, so they are not opt-in; they run with the
/// platform suite (`scripts/test.sh platform`) and also on their own with or without the grant, asserting whichever
/// answer the driver's reported trust implies.
///
/// Swift Testing runs this suite in parallel with the serialized `PlatformChecks`, so every check here talks to a
/// private driver on its own channel folder, never to the run's shared one, and sends only commands that read: never
/// `restoreAll`, which could put a setting back in the middle of PN-M6 or PN-M7.
@Suite(.serialized, .scratchDirectory) final class TestDriverChecks {
    /// This check's private driver.
    let driver: TestDriver

    /// Starts a private driver on a fresh channel folder in this check's scratch scope, deleted when the check ends.
    init() throws {
        driver = try TestDriver.launch(try Repository.scratchFolder(named: "driver-checks"))
    }

    /// Quits the private driver.
    deinit {
        _ = try? driver.send(.quit, timeout: .seconds(5))
    }

    /// `scripts/bundle-test-driver.sh` signs with the Identity.plist identity through `bundle.sh sign`, so the
    /// designated requirement names the driver's identifier, Apple's anchor, the identity's leaf and the developer
    /// intermediate and holds no cdhash (the property that keeps the Accessibility grant across rebuilds), and the
    /// bundle is an LSUIElement application that is not Fabric.
    @Test func driverBundleIsSignedWithARequirementThatSurvivesRebuilds() throws {
        // Arrange
        let output = try Repository.scratchFolder(named: "driver-bundle")
        let scratch = Repository.root.appending(path: "build/platform-swiftpm").path(percentEncoded: false)
        let leaf = try BundleSigningTests.identityName()

        // Act
        let assembly = try Processes.script("bundle-test-driver.sh", ["--output", output.path(percentEncoded: false), "--scratch-path", scratch])
        let app = output.appending(path: "Fabric Test Driver.app", directoryHint: .isDirectory)
        let requirement = try Processes.tool("/usr/bin/codesign", ["-dr", "-", app.path(percentEncoded: false)]).standardOutput
        let identifier = try Repository.plistString("CFBundleIdentifier", in: app.appending(path: "Contents/Info.plist"))
        let agentElement = try Processes.tool(
            "/usr/bin/plutil", ["-extract", "LSUIElement", "raw", "-o", "-", app.appending(path: "Contents/Info.plist").path(percentEncoded: false)])

        // Assert
        #expect(assembly.status == 0)
        #expect(assembly.standardOutput.hasSuffix("Fabric Test Driver.app\n"))
        #expect(identifier == "app.fabric.mac.testdriver")
        #expect(requirement.contains("identifier \"app.fabric.mac.testdriver\""))
        #expect(requirement.contains("anchor apple generic"))
        #expect(requirement.contains("certificate leaf[subject.CN] = \"\(leaf)\""))
        #expect(requirement.contains("certificate 1[field.1.2.840.113635.100.6.2.1]"))
        #expect(!requirement.contains("cdhash"))
        #expect(agentElement.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "true")
    }

    /// `dumpTree` reads another application's tree without changing anything: with the grant the Dock's tree lists the
    /// Finder's application item (the Dock always keeps it), without it the command answers `accessibilityNotGranted`.
    @Test func treeDumpListsTheDocksFinderItemAccordingToTheDriversOwnTrust() throws {
        // Arrange
        let target = TreeDumpTarget(root: .application(bundleIdentifier: "com.apple.dock"), preparation: .nothing, maxDepth: 3)

        // Act
        let status = try driver.currentStatus()
        let answer = try driver.send(.dumpTree(target: target), timeout: .seconds(10))

        // Assert
        switch (status.accessibility, answer) {
        case (.granted, .tree(let lines)):
            #expect(lines.contains { $0.contains("AXDockItem/AXApplicationDockItem") && $0.contains("title=\"Finder\"") })
        case (.notGranted, _):
            #expect(answer == .accessibilityNotGranted(instruction: status.instruction))
        case (.granted, _):
            Issue.record("dumpTree answered \(answer)")
        }
    }

    /// Started through LaunchServices, the driver reports its own trust and the one-time step; a command that needs the
    /// grant answers `accessibilityNotGranted` with exactly that step when it is missing, and answers from the
    /// interface (here: no such banner) when it is granted, instead of hanging either way.
    @Test func interfaceCommandsAnswerAccordingToTheDriversOwnTrust() throws {
        // Arrange
        let text = "no-such-notification-\(UUID().uuidString)"
        let match = NotificationMatch(appName: "Fabric Platform Test", text: text)

        // Act
        let status = try driver.perform(.status) { (result: DriverResult) -> DriverStatus? in
            guard case .status(let report) = result else {
                return nil
            }
            return report
        }
        let answer = try driver.send(.findNotification(match: match, scope: .banner), timeout: .seconds(2))

        // Assert
        let expected: DriverResult = switch status.accessibility {
        case .granted: .notFound(what: "a banner showing \"\(text)\" of Fabric Platform Test")
        case .notGranted: .accessibilityNotGranted(instruction: status.instruction)
        }
        #expect(answer == expected)
        #expect(status.instruction.contains("System Settings > Privacy & Security > Device Control and Data Access"))
        #expect(status.instruction.contains("Fabric Test Driver.app"))
        #expect(status.screenRecordingInstruction.contains("Privacy & Security > Screen & System Audio Recording"))
        #expect(status.pid == driver.status.pid)
    }

    /// Every driver launch reports the one machine-wide settings journal (`PlatformState.journal`, under Application
    /// Support), never a file inside a checkout, so a run in any worktree or clone sees what a crashed run elsewhere
    /// left changed and deleting `build/` cannot lose it; `scripts/test.sh` refuses a driver that reports another file.
    @Test func driverJournalsSettingsInTheMachineWideFileOutsideTheCheckout() throws {
        // Arrange
        let expected = PlatformState.journal.path(percentEncoded: false)
        let checkout = Repository.root.standardizedFileURL.path(percentEncoded: false)

        // Act
        let status = try driver.currentStatus()

        // Assert
        #expect(status.journalPath == expected)
        #expect(!status.journalPath.hasPrefix(checkout))
    }

    /// The programmatic presence sources need no grant: Finder is one regular process (an app-switcher entry) that
    /// LaunchServices types as Foreground; its Dock tile is counted with the grant and reported as not observable
    /// without it.
    @Test func presenceOfARunningApplicationIsReportedWithoutTheGrant() throws {
        // Arrange
        let finder = PresenceTarget(bundleIdentifier: "com.apple.finder", bundlePath: "/System/Library/CoreServices/Finder.app")

        // Act
        let report = try driver.presence(of: finder)
        let trust = driver.status.accessibility

        // Assert
        #expect(report.processes.count == 1)
        #expect(report.processes.first?.policy == .regular)
        #expect(report.processes.first?.launchServicesType == "Foreground")
        #expect(report.dockTiles == (trust == .granted ? .observed(count: 1) : .notObservable(reason: "accessibilityNotGranted")))
    }

    /// A line that is not a request is answered with `failed` under the id it carries, and the driver keeps serving:
    /// the next request is answered normally, by the same process.
    @Test func undecodableRequestIsRefusedAndTheChannelKeepsServing() throws {
        // Arrange
        let id = "malformed-\(UUID().uuidString)"
        let line = Data(#"{"id":"\#(id)","timeoutMilliseconds":1000,"command":{"noSuchCommand":{}}}"#.utf8)

        // Act
        let refusal = try driver.exchange(line, id: id, waiting: .seconds(10), for: "a malformed line")
        let next = try driver.currentStatus()

        // Assert
        #expect(refusal == .failed(reason: "the request does not decode"))
        #expect(next.pid == driver.status.pid)
        #expect(next.instruction == driver.status.instruction)
    }

    /// Started outside LaunchServices with a relative channel folder, the driver refuses its arguments with `EX_USAGE`
    /// before it opens any channel.
    @Test func relativeChannelFolderIsRefusedWithUsageStatus() throws {
        // Arrange
        let executable = TestDriver.bundle.appending(path: "Contents/MacOS/FabricTestDriver")

        // Act
        let outcome = try Processes.run(executable, arguments: ["--channel", "relative/folder"], timeout: .seconds(10))

        // Assert
        #expect(outcome.status == 64)
    }
}
