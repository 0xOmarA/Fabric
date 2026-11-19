import AppKit
import FabricAppRole
import FabricPlatform
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Help › Export Logs… as an assistive client reads it (DESIGN.md 3.24.12, 3.32.6), in the composed window with the app
/// told a screen reader is there (`AXEnhancedUserInterface`, as VoiceOver sets it): the sheet's controls read
/// something before and after the export, and the outcome is announced once, at medium priority, through the window's
/// announcements, since Export Logs… itself gives way to the progress line and then to the result.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ExportLogsAccessibilityTests {
    /// The sheet before and after an export: Export Logs…, then the result line's Done, and Close, each read; the result
    /// sentence is announced once at medium priority, and nothing is announced while VoiceOver does not run.
    @Test func theSheetReadsItsControlsAndAnnouncesTheOutcome() async throws {
        // Arrange
        let scene = try AppScene()
        let window = MainWindowController(parts: scene.parts)
        window.present()
        let application = try #require(AccessibilityElement(NSApplication.shared))
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        window.router.perform(.exportLogs, sender: nil)
        let sheet = try #require(window.exportSheet)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 260), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = sheet
        host.layoutIfNeeded()
        let before = scene.announcements.spoken.count

        // Act
        let idleBuilt = await SwiftUIFormsAccessibilityTests.treesBuilt(in: host)
        let idle = SwiftUIFormsAccessibilityTests.unread(in: host)
        let exportButton = SwiftUIFormsAccessibilityTests.find(in: host) { $0.role == "AXButton" && ($0.title == LogExportCopy.button || $0.label == LogExportCopy.button) }
        sheet.model.begin(chooser: scene.parts.chooser, on: nil)
        await scene.settled { await sheet.model.settled() }
        host.layoutIfNeeded()
        let finishedBuilt = await SwiftUIFormsAccessibilityTests.treesBuilt(in: host)
        let finished = SwiftUIFormsAccessibilityTests.unread(in: host)
        let done = SwiftUIFormsAccessibilityTests.find(in: host) { $0.role == "AXButton" && ($0.title == LogExportCopy.done || $0.label == LogExportCopy.done) }
        let announced = Array(scene.announcements.spoken.dropFirst(before))
        let priorities = Array(scene.announcements.priorities.dropFirst(before))
        sheet.model.dismiss()
        scene.screenReader.state = .notRunning
        sheet.model.begin(chooser: scene.parts.chooser, on: nil)
        await scene.settled { await sheet.model.settled() }
        let announcedWithoutVoiceOver = scene.announcements.spoken.count - before - announced.count
        sheet.closeSheet(nil)
        host.close()

        // Assert
        #expect(idleBuilt && finishedBuilt)
        #expect(idle.findings.isEmpty && finished.findings.isEmpty, "\(idle.findings + finished.findings)")
        #expect(exportButton != nil && done != nil)
        guard case .finished(let file, let result) = sheet.model.state else {
            Issue.record("the export did not finish: \(sheet.model.state)")
            return
        }
        #expect(announced == [LogExportCopy.result(result, file: file.lastPathComponent)], "\(announced)")
        #expect(priorities == [.medium])
        #expect(announcedWithoutVoiceOver == 0)
    }
}
