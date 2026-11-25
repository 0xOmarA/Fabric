import AppKit
import FabricAppRole
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Native window actions run in a background child so they affect only that process and its offscreen window.
@MainActor
@Suite(.scratchDirectory)
struct NativeShortcutWindowGuiTests {
    /// A reassigned Hide key sends AppKit's hide(_:) action and a reassigned Minimize key minimizes the child's own window.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "gui"), arguments: NativeWindowAction.allCases)
    func assignedWindowKeyChangesTheOffscreenChild(_ action: NativeWindowAction) async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "native-shortcut")
        let arguments = ProcessInfo.processInfo.arguments
        let helper = try #require(arguments.first)
        let bundleFlag = try #require(arguments.firstIndex(of: "--test-bundle-path"))
        let bundle = try #require(arguments.dropFirst(bundleFlag + 1).first)
        let result = folder.appending(path: "native-shortcut-result")
        let child = Process()
        child.executableURL = URL(filePath: helper)
        child.arguments = [
            "--test-bundle-path", bundle, "--filter", "NativeShortcutWindowGuiTests/ownWindowActionChild",
            bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment[NativeWindowAction.scenarioVariable] = action.rawValue
        environment[NativeWindowAction.resultVariable] = result.path(percentEncoded: false)
        child.environment = environment
        let log = folder.appending(path: "native-shortcut-child.log")
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        child.standardOutput = output
        child.standardError = output

        // Act
        let status = try await withCheckedThrowingContinuation { (finished: CheckedContinuation<Int32, any Error>) in
            child.terminationHandler = { process in finished.resume(returning: process.terminationStatus) }
            do {
                try child.run()
            } catch {
                child.terminationHandler = nil
                finished.resume(throwing: error)
            }
        }
        let outcome = try? String(contentsOf: result, encoding: .utf8)
        let diagnostic = outcome ?? (try? String(contentsOf: log, encoding: .utf8)) ?? "no child result"

        // Assert
        #expect(status == 0 && outcome == "changed", "\(action.rawValue): \(diagnostic), exit \(status)")
    }

    /// The child sends the equivalent to its own AppKit menu without posting an event to the session.
    @Test(.enabled(if: NativeWindowAction.requested != nil))
    func ownWindowActionChild() throws {
        // Arrange
        let action = try #require(NativeWindowAction.requested)
        let result = URL(filePath: try #require(ProcessInfo.processInfo.environment[NativeWindowAction.resultVariable]))
        let app = try #require(FabricApplication.shared as? FabricApplication)
        app.bringForward = {}
        _ = app.setActivationPolicy(.accessory)
        let bindings = ShortcutBindings()
        let menu = MainMenuBuilder.build(bindings: bindings)
        app.mainMenu = menu.menu
        app.finishLaunching()
        try #require(!app.isActive)
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 360, height: 240),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(OffscreenWindow.origin)
        try #require(window.frame.origin == OffscreenWindow.origin, "window created at \(window.frame)")
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try #require(!app.isActive && window.frame.origin == OffscreenWindow.origin, "window at \(window.frame), active \(app.isActive)")
        let command = action.command
        let hostMenu = try #require(menu.menu(action == .hide ? .application : .window))
        let item = try #require(hostMenu.items.first { $0.representedObject as? String == command.id })
        let hider = HideRecorder()
        item.target = action == .hide ? hider : window
        let defaultKey = try #require(command.defaultKeys.first)
        let changedKey = MenuKeyEquivalent("j", [.command, .option, .control])
        let oldEvent = try Self.event(defaultKey, in: window)
        let newEvent = try Self.event(changedKey, in: window)

        // Act
        let before = action.changed(hider: hider, window: window)
        let assigned = bindings.set([changedKey], for: command)
        let stale = hostMenu.performKeyEquivalent(with: oldEvent)
        let handled = hostMenu.performKeyEquivalent(with: newEvent)
        RunLoopPump.until { action.changed(hider: hider, window: window) }
        let changed = !before && action.changed(hider: hider, window: window)
        let safe = !app.isActive
        let passed = assigned == .available && !stale && handled && changed && safe
        try (passed ? "changed" : "old handled \(stale), new handled \(handled), changed \(changed), inactive \(safe)")
            .write(to: result, atomically: true, encoding: .utf8)

        // Assert
        #expect(passed)
    }

    /// A synthetic key equivalent scoped to the child's own offscreen window.
    private static func event(_ key: MenuKeyEquivalent, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.key, charactersIgnoringModifiers: key.key, isARepeat: false, keyCode: 0))
    }
}

/// AppKit actions with effects confined to the test process.
nonisolated enum NativeWindowAction: String, CaseIterable, Sendable {
    /// Sends AppKit's hide(_:) action.
    case hide
    /// Minimizes only the test window.
    case minimize

    /// Selects the child's action.
    static let scenarioVariable = "FABRIC_NATIVE_SHORTCUT_SCENARIO"
    /// The private path where the child records its result.
    static let resultVariable = "FABRIC_NATIVE_SHORTCUT_RESULT"

    /// The child's requested action.
    static var requested: Self? { ProcessInfo.processInfo.environment[scenarioVariable].flatMap(Self.init(rawValue:)) }

    /// The declaration that supplies the live menu item.
    var command: ShortcutCommand { self == .hide ? WindowShortcuts.hideFabric : WindowShortcuts.minimize }

    /// Whether the action took effect: Hide's action reached `hider` once, or AppKit minimized the child's own window.
    @MainActor func changed(hider: HideRecorder, window: NSWindow) -> Bool {
        self == .hide ? hider.hides == 1 : window.isMiniaturized
    }
}

/// Receives the Hide item's AppKit action, `hide(_:)`, in place of the application: macOS does not hide a test process
/// that has no app bundle, so Hide is checked at the action it sends, while Minimize acts on the child's real window.
@MainActor
final class HideRecorder: NSObject {
    /// How many times the action arrived.
    private(set) var hides = 0

    /// AppKit's Hide action.
    @objc func hide(_ sender: Any?) {
        hides += 1
    }
}
