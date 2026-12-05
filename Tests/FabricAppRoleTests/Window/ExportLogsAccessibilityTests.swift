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
}
