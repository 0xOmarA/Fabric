import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricUI
import SwiftUI
import Testing

/// The open and save panels run as sheets on the window that asked for them, never as panels of their own
/// (`FilePanels`): AppKit centres a panel of its own on the main display as it shows it, so with the run asking for
/// the built-in display (`WindowScreenPlacement`) it would show on the external display first, while a sheet shows on
/// its window, which was placed before it showed. With no window on screen no panel shows at all. Each form that asks
/// for a file (Choose Photo… in an account's form, Export Logs and the key export and import through the file chooser)
/// hands its panel the window it is in; the SwiftUI forms read it with `HostWindowReader`. The panels here are recorders
/// that answer at once, and the windows say they are on screen without ever reaching it.
@MainActor
@Suite
struct FilePanelsTests {
    /// A picture the user chose.
    static let picture = URL(filePath: "/Users/ava/Pictures/garden.png")

    /// A panel runs as a sheet on the window on screen that asked for it, and its answer is what the user chose.
    @Test func panelRunsAsASheetOnTheWindowThatAskedForIt() {
        // Arrange
        let record = PanelRecord(answer: [Self.picture])
        let window = ShownWindow.make()
        var chosen: [[URL]] = []

        // Act
        record.panels.choose(.openFiles(visual: true), on: window) { chosen.append($0) }

        // Assert
        #expect(record.asked == [.openFiles(visual: true)])
        #expect(record.windows.count == 1 && record.windows.first === window)
        #expect(chosen == [[Self.picture]])
    }

    /// With no window, or a window that is not on screen (where AppKit would run the sheet as a panel of its own,
    /// centred on the main display), no panel runs and nothing is chosen.
    @Test func noPanelRunsWithoutAWindowOnScreen() {
        // Arrange
        let record = PanelRecord(answer: [Self.picture])
        let hidden = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        hidden.isReleasedWhenClosed = false
        var chosen: [[URL]] = []

        // Act
        record.panels.choose(.openFile, on: nil) { chosen.append($0) }
        record.panels.choose(.openFile, on: hidden) { chosen.append($0) }

        // Assert
        #expect(record.asked.isEmpty)
        #expect(chosen == [[], []])
    }

    /// The file chooser behind Export Logs and the key export and import runs a save panel offering the suggested name
    /// and an open panel for one file, each as a sheet on the window it is given, and answers the file or nil.
    @Test func fileChooserRunsItsPanelsAsSheetsOnTheWindowItIsGiven() {
        // Arrange
        let destination = URL(filePath: "/Users/ava/Desktop/fabric-logs.txt")
        let saving = PanelRecord(answer: [destination])
        let opening = PanelRecord(answer: [])
        let window = ShownWindow.make()
        var answers: [URL?] = []

        // Act
        PanelFileChooser(panels: saving.panels).chooseExportDestination(suggestedName: "fabric-logs.txt", on: window) { answers.append($0) }
        PanelFileChooser(panels: opening.panels).chooseImportSource(on: window) { answers.append($0) }

        // Assert
        #expect(saving.asked == [.save(suggestedName: "fabric-logs.txt")])
        #expect(opening.asked == [.openFile])
        #expect((saving.windows + opening.windows).allSatisfy { $0 === window })
        #expect(answers == [destination, nil])
    }

    /// Choose Photo… in an account's form runs an open panel for one picture as a sheet on the window it is given (the
    /// Settings window the form is in); the chosen file becomes the photo, and a cancelled panel does nothing.
    @Test func accountFormsChoosePhotoIsASheetOnItsWindow() throws {
        // Arrange
        let choosing = PanelRecord(answer: [Self.picture])
        let cancelling = PanelRecord(answer: [])
        var performed: [AccountFormAction] = []
        let facts = try Self.facts()
        let window = ShownWindow.make()

        // Act
        AccountFormModel(facts: facts, chooser: PanelFileChooser(panels: choosing.panels)) { performed.append($0) }.choosePhoto(on: window)
        AccountFormModel(facts: facts, chooser: PanelFileChooser(panels: cancelling.panels)) { performed.append($0) }.choosePhoto(on: window)

        // Assert
        #expect(choosing.asked == [.openPicture] && cancelling.asked == [.openPicture])
        #expect((choosing.windows + cancelling.windows).allSatisfy { $0 === window })
        #expect(performed == [.choosePhoto(Self.picture)])
    }

    /// `HostWindowReader` behind a SwiftUI view reads the window the view is in, among the app's windows: the window a
    /// SwiftUI form hands its panel.
    @Test func hostWindowReaderReadsTheWindowTheViewIsIn() {
        // Arrange
        _ = NSApplication.shared
        let host = HostWindow()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: Text("Export Logs…").background(HostWindowReader(host: host)))
        let before = host.window

        // Act
        window.contentView = view
        view.layoutSubtreeIfNeeded()

        // Assert
        #expect(before == nil)
        #expect(host.window === window)
    }

    /// The facts of a full account's form whose server lets the photo be changed.
    static func facts() throws -> AccountFormFacts {
        let account = SettingsAccount(key: try AccountKey(String(repeating: "c", count: 32)), userId: try UserId("@ava:example.org"), displayName: nil, access: .member)
        return AccountFormFacts(
            account: account, server: "example.org", displayName: "Ava", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
    }
}

/// A window that says it is on screen and never reaches it: `isVisible` holds, and nothing orders it front.
final class ShownWindow: NSWindow {
    /// Always on screen, as far as the code under test can tell.
    override var isVisible: Bool {
        true
    }

    /// A titled window that says it is on screen.
    static func make() -> ShownWindow {
        let window = ShownWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// A window that says it is on screen holding `controller`'s view, as a sheet's own window does.
    static func holding(_ controller: NSViewController) -> ShownWindow {
        let window = make()
        window.contentViewController = controller
        return window
    }
}

/// Panels that record each one asked for and the window it was a sheet on, and answer `answer` at once.
@MainActor
final class PanelRecord {
    /// The panels asked for, oldest first.
    private(set) var asked: [FilePanelKind] = []
    /// The window each one was a sheet on.
    private(set) var windows: [NSWindow] = []
    /// What every panel answers.
    let answer: [URL]

    /// A record whose panels answer `answer`.
    init(answer: [URL]) {
        self.answer = answer
    }

    /// The panels, which record and answer.
    var panels: FilePanels {
        FilePanels { [self] kind, window, chosen in
            asked.append(kind)
            windows.append(window)
            chosen(answer)
        }
    }
}
