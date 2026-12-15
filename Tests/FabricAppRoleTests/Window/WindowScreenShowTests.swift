import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

@testable import FabricAppRole

/// The app's windows reach the screen placed on the display the run asks for (`WindowScreenPlacement`): with
/// `FABRIC_WINDOW_SCREEN=builtin` and the Mac's built-in display to the right of the external one, a window that would
/// open on the external display already has its built-in frame when it is asked to show. A window ordered front while
/// Fabric is not the active app becomes neither key nor main, so nothing else would move it before it showed on the
/// external display. The account's windows (View Source, verification, the media viewers) open through the account's
/// scope; Settings and Help through the window's presentation (`SurfacePresentation.orderFront`, whose on-screen half
/// places). The scope's windows here are recorders that note their frame when asked to show and never reach the window
/// server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowScreenShowTests {
    /// The account the windows belong to.
    static let account = try! AccountKey("cccccccccccccccccccccccccccccccc")
    /// The external display, primary: 2560 x 1440 pt with a 25 pt menu bar.
    static let external = PlacementScreen(
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415), isBuiltin: false)
    /// The built-in display to its right: 1512 x 982 pt with a 33 pt menu bar and a 60 pt Dock at its foot.
    static let builtin = PlacementScreen(
        frame: CGRect(x: 2560, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 2560, y: 60, width: 1512, height: 889), isBuiltin: true)
    /// A window's frame centred on the external display.
    static let onExternal = CGRect(x: 880, y: 400, width: 800, height: 615)
    /// The same window moved to the built-in display, still centred.
    static let onBuiltin = CGRect(x: 2916, y: 197, width: 800, height: 615)

    /// A scope showing on screen over a run that asks for the built-in display beside the external one.
    static func scope() -> AccountUIScope {
        let screens = [external, builtin]
        let placement = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
        return AccountUIScope(account: account, prompts: ScriptedPrompts(), presentation: .onScreen, tasks: ModelTasks(), screen: placement)
    }

    /// A recorder of a borderless window centred on the external display.
    static func controller() -> ShownFrameRecorder {
        let window = NSWindow(contentRect: onExternal, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return ShownFrameRecorder(window: window)
    }

    /// A View Source window and a verification window the account's scope opens are on the built-in display when they
    /// are asked to show, and so is the verification window opened again after it was left on the external display.
    @Test func windowsTheAccountsScopeOpensArePlacedBeforeTheyShow() throws {
        // Arrange
        let scope = Self.scope()
        let source = Self.controller()
        let verification = Self.controller()

        // Act
        let opened = (scope.open(source, as: .sourceWindow), scope.open(verification, as: .verification))
        verification.window?.setFrame(Self.onExternal, display: false)
        scope.reopen(verification)

        // Assert
        #expect(opened.0 != nil && opened.1 != nil)
        #expect(source.shownAt == [Self.onBuiltin])
        #expect(verification.shownAt == [Self.onBuiltin, Self.onBuiltin])
    }

    /// Displays as `external` and `builtin`, far from any display a Mac has, for the tests that run AppKit's own show
    /// paths over a window that never reaches the window server: had one reached it, it would show on no display.
    static let farExternal = PlacementScreen(
        frame: CGRect(x: -60000, y: -60000, width: 2560, height: 1440), visibleFrame: CGRect(x: -60000, y: -60000, width: 2560, height: 1415),
        isBuiltin: false)
    /// The far built-in display, to the far external display's right.
    static let farBuiltin = PlacementScreen(
        frame: CGRect(x: -57440, y: -60000, width: 1512, height: 982), visibleFrame: CGRect(x: -57440, y: -59940, width: 1512, height: 889),
        isBuiltin: true)
    /// `onExternal` on the far external display.
    static let farOnExternal = CGRect(x: -59120, y: -59600, width: 800, height: 615)
    /// `onBuiltin` on the far built-in display.
    static let farOnBuiltin = CGRect(x: -57084, y: -59803, width: 800, height: 615)

    /// A placement for a run that asks for the built-in display, over the far displays.
    static func farPlacement() -> WindowScreenPlacement {
        let screens = [farExternal, farBuiltin]
        return WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { screens })
    }

    /// A recorder window at `frame` that `center()` puts centred on the far external display, as AppKit centres a window
    /// on the main display.
    static func recorder(at frame: CGRect = farOnExternal) -> OrderRecordingWindow {
        let window = OrderRecordingWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.centredFrame = farOnExternal
        return window
    }

    /// The main window of `scene`'s parts, on screen over the far displays, with `window` in place of its own, centred on
    /// the far external display (taking the window's content sizes it to the content, so its frame is set after).
    static func mainWindow(of scene: AppScene, showing window: OrderRecordingWindow) -> MainWindowController {
        var parts = scene.parts
        parts.presentation = .onScreen
        parts.screen = farPlacement()
        let controller = MainWindowController(parts: parts)
        controller.window = window
        window.setFrame(farOnExternal, display: false)
        return controller
    }

    /// Completing launch orders a deferred window once and leaves foreground ownership to LaunchServices.
    @Test(arguments: [false, true]) func launchCompletionRespectsWorkspaceActivation(isSuite: Bool) throws {
        // Arrange
        let scene = try AppScene()
        scene.parts.presentation = .onScreen
        scene.parts.screen = Self.farPlacement()
        let composition = scene.composition()
        let delegate = AppDelegate(composition: composition, events: AppEvents())
        composition.ordersWindowAtLaunchEnd = true
        let controller = composition.prepareWindow()
        let shown = Self.recorder()
        controller.window = shown
        shown.saysOnScreen = true


        // Act
        composition.ordersWindowAtLaunchEnd = isSuite
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))


        // Assert
        #expect(shown.orderedBy == ["makeKeyAndOrderFront"])
        #expect(scene.activations.count == 0)
    }

    /// A form or the verification window the account's scope opens (`AccountUIScope.open(_:as:closed:)`) is centred
    /// where AppKit centres it, then moved to the built-in display, before it is ordered front.
    @Test func windowTheAccountsScopeOpensIsCentredOnTheBuiltInDisplayBeforeItShows() {
        // Arrange
        let scope = AccountUIScope(
            account: Self.account, prompts: ScriptedPrompts(), presentation: .onScreen, tasks: ModelTasks(), screen: Self.farPlacement())
        let form = Self.recorder(at: CGRect(x: -59900, y: -59900, width: 800, height: 615))
        let verification = Self.recorder(at: CGRect(x: -59900, y: -59900, width: 800, height: 615))

        // Act
        let opened = (scope.open(form, as: .form), scope.open(verification, as: .verification))

        // Assert
        #expect(opened.0 != nil && opened.1 != nil)
        #expect(form.centred == 1 && verification.centred == 1)
        #expect(form.orderedAt == [Self.farOnBuiltin])
        #expect(verification.orderedAt == [Self.farOnBuiltin])
    }

    /// Even when the display clamps the original size, the split panes attach at their final width.
    @Test(arguments: [CGSize(width: 925, height: 660), CGSize(width: 1660, height: 980)])
    func displayPlacementFinishesBeforeTheConversationIsAttached(size: CGSize) throws {
        // Arrange
        let scene = try AppScene()
        var parts = scene.parts
        parts.presentation = .offscreen(SurfaceRecorder())
        parts.screen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { [Self.external, Self.builtin] })
        parts.windowSize = size
        var resized: [ObjectIdentifier] = []
        let observation = NotificationObservation(center: .default, duringPostOf: [NSWindow.didResizeNotification]) { object in
            if let window = object as? ShellWindow, window.contentViewController is ShellRootController {
                resized.append(ObjectIdentifier(window))
            }
        }

        // Act
        let controller = MainWindowController(parts: parts)
        observation.cancel()
        let window = try #require(controller.window)
        let frame = window.frame

        // Assert
        #expect(!resized.contains(ObjectIdentifier(window)))
        #expect(Self.builtin.visibleFrame.contains(frame))
        #expect(frame.width == min(size.width, Self.builtin.visibleFrame.width))
        #expect(frame.height == min(size.height, Self.builtin.visibleFrame.height))
        #expect(controller.shell.view.frame.size == frame.size)
        #expect(window.toolbar != nil)
    }

    /// The main window is on the built-in display as soon as it is made, before anything presents it: a composition
    /// that never presents its window still has fields that take text, and the text input bubble the system attaches
    /// to the window opens where AppKit believes the window is (2026-11-13, AppKit's default place on the main display).
    @Test func mainWindowIsPlacedAsItIsMadeBeforeAnyPresent() throws {
        // Arrange
        let scene = try AppScene()
        let external = PlacementScreen(
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415), isBuiltin: false)
        let builtin = PlacementScreen(
            frame: CGRect(x: -1728, y: 0, width: 1728, height: 1117), visibleFrame: CGRect(x: -1728, y: 0, width: 1728, height: 1084), isBuiltin: true)
        var parts = scene.parts
        parts.presentation = .offscreen(SurfaceRecorder())
        parts.screen = WindowScreenPlacement(environment: ["FABRIC_WINDOW_SCREEN": "builtin"], screens: { [external, builtin] })

        // Act
        let controller = MainWindowController(parts: parts)

        // Assert
        let frame = try #require(controller.window?.frame)
        #expect(builtin.visibleFrame.contains(frame), "\(frame)")
        #expect(controller.window?.isVisible == false)
    }

    /// The Window menu names the main window once: its own Fabric item brings it forward, so AppKit's list of open
    /// windows leaves it out (N28M-22: the menu listed "Fabric" twice while one window showed, and a conversation's name
    /// beside Fabric once one was open, two items for one window).
    @Test func theWindowMenuListsTheMainWindowOnlyAsItsFabricItem() throws {
        // Arrange
        let scene = try AppScene()
        var parts = scene.parts
        parts.presentation = .offscreen(SurfaceRecorder())

        // Act
        let controller = MainWindowController(parts: parts)

        // Assert
        let window = try #require(controller.window)
        #expect(window.isExcludedFromWindowsMenu)
    }

    /// A form the account's scope opens while the composition keeps windows off screen is centred on the built-in
    /// display all the same and never ordered front: its fields still take text, and the text input bubble the system
    /// attaches to the window opens where AppKit believes the window is.
    @Test func windowTheAccountsScopeOpensOffScreenIsPlacedAndNeverShown() {
        // Arrange
        let scope = AccountUIScope(
            account: Self.account, prompts: ScriptedPrompts(), presentation: .offscreen(SurfaceRecorder()), tasks: ModelTasks(),
            screen: Self.farPlacement())
        let form = Self.recorder(at: CGRect(x: -59900, y: -59900, width: 800, height: 615))

        // Act
        let opened = scope.open(form, as: .form)

        // Assert
        #expect(opened != nil)
        #expect(form.frame == Self.farOnBuiltin)
        #expect(form.orderedAt.isEmpty)
    }

    /// The main window is on the built-in display when `present()` first orders it front, with the placement of the
    /// window's parts, and it saves no frame from then on (its frame autosave name is cleared before the move).
    @Test func mainWindowIsPlacedBeforeItFirstShowsAndSavesNoPlacedFrame() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)
        window.setFrameAutosaveName("FabricMainWindowTest-\(UUID().uuidString)")

        // Act
        controller.present()

        // Assert
        #expect(window.orderedAt == [Self.farOnBuiltin])
        #expect(window.frameAutosaveName.isEmpty)
        #expect(window.saves.isEmpty)
    }

    /// A main window kept off screen is placed on the built-in display all the same, and never ordered front: its focused
    /// field still takes text, and what the system attaches to the window for it (the text input bubble that stood on the
    /// owner's external display on 2026-11-13) opens where AppKit believes the window is.
    @Test func mainWindowKeptOffScreenIsPlacedAndNeverShown() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        var parts = scene.parts
        parts.presentation = .offscreen(SurfaceRecorder())
        parts.screen = Self.farPlacement()
        let controller = MainWindowController(parts: parts)
        controller.window = window
        window.setFrame(Self.farOnExternal, display: false)

        // Act
        controller.present()

        // Assert
        #expect(window.frame == Self.farOnBuiltin)
        #expect(window.orderedAt.isEmpty)
    }

    /// Every later show of the main window goes through the on-screen half of its presentation
    /// (`SurfacePresentation.orderFront`), which places it first: the last state (an activation with no destination, an
    /// account whose store cannot be read) and `bringForward()`, which the Dock, Window › Fabric, the call window's name
    /// capsule and a Dock click with no window visible use. Each time the window was left on the external display, it
    /// is on the built-in display when AppKit's `showWindow(_:)` orders it front.
    @Test func mainWindowIsPlacedEachTimeItIsBroughtBack() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)

        // Act
        controller.showLastState()
        window.setFrame(Self.farOnExternal, display: false)
        controller.bringForward()

        // Assert
        #expect(window.orderedAt == [Self.farOnBuiltin, Self.farOnBuiltin])
    }

    /// Help › Export Logs… and Help › Report a Problem… stay enabled after Close Window, and a sheet begun on a window
    /// that is not on screen runs as a window of its own, which AppKit shows on the main display. Each item's sheet
    /// begins on the main window only after the window was placed on the built-in display and ordered front.
    @Test func exportLogsAndReportAProblemShowTheMainWindowPlacedBeforeTheirSheetBegins() throws {
        // Arrange
        let scene = try AppScene()
        let exportWindow = Self.recorder()
        let export = Self.mainWindow(of: scene, showing: exportWindow)
        let reportWindow = Self.recorder()
        let report = Self.mainWindow(of: scene, showing: reportWindow)

        // Act
        export.perform(.exportLogs)
        report.perform(.reportProblem)

        // Assert
        #expect(export.exportSheet != nil && report.exportSheet != nil)
        #expect(exportWindow.orderedAt == [Self.farOnBuiltin])
        #expect(exportWindow.sheetsBegun == [1])
        #expect(reportWindow.orderedAt == [Self.farOnBuiltin])
        #expect(reportWindow.sheetsBegun == [1])
    }

    /// An activation brings the main window forward for a destination it shows, placed on the built-in display, before
    /// it navigates there (`bringForward(toShow:)`), so a refusal the navigation says on it (an account that is not
    /// signed in, accounts that cannot be read) begins on a window on screen; a Settings pane shows in the Settings
    /// window, and the main window is left as it is.
    @Test func anActivationBringsTheMainWindowForwardPlacedForWhatItShows() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)
        let room = Destination.room(Self.account, .room(try RoomId("!plans:fabric.test")), via: [])

        // Act
        controller.bringForward(toShow: .settings(.notifications))
        let forSettings = window.orderedAt
        controller.bringForward(toShow: room)

        // Assert
        #expect(forSettings.isEmpty)
        #expect(window.orderedAt == [Self.farOnBuiltin])
    }

    /// The call window's name capsule shows the call's conversation and brings the main window forward placed on the
    /// built-in display before AppKit orders it front (a plain `showWindow(_:)` would order it front where it is).
    @Test func theCallWindowsNameCapsuleBringsTheMainWindowForwardPlaced() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)

        // Act
        controller.showCallConversation(try RoomId("!plans:fabric.test"), of: Self.account)

        // Assert
        #expect(!window.orderedAt.isEmpty)
        #expect(window.orderedAt.allSatisfy { $0 == Self.farOnBuiltin })
    }

    /// The app menu opens About as a centered sheet on the main window.
    @Test func aboutOpensInTheMainWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let delegate = AppDelegate(composition: open.composition, events: AppEvents())
        let item = open.window.menuBar.menu.items.first?.submenu?.items.first
        let host = try #require(open.window.window)

        // Act
        let enabled = item.map { delegate.validateMenuItem($0) } ?? false
        delegate.showAboutFabric(item)
        let dialog = try #require(delegate.about)
        let shown = host.attachedSheet === dialog
        let centered = abs(host.frame.midX - dialog.frame.midX) < 1 && abs(host.frame.midY - dialog.frame.midY) < 1
        dialog.performClose(nil)
        let closed = host.attachedSheet == nil
        await open.close()

        // Assert
        #expect(item?.action == #selector(AppDelegate.showAboutFabric(_:)))
        #expect(enabled && shown && centered && closed)
    }

    /// A Dock click with no window visible (`applicationShouldHandleReopen`) and the last state bring the main window
    /// back through the window's presentation, which places it before it shows on screen: off screen each records the
    /// main window shown (a plain `showWindow(_:)` would put it on screen unplaced, and record nothing).
    @Test func dockClickAndTheLastStateBringTheMainWindowBackThroughItsPresentation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let delegate = AppDelegate(composition: open.composition, events: AppEvents())
        guard case .offscreen(let surfaces) = open.scene.parts.presentation else {
            Issue.record("the scene presents on screen")
            await open.close()
            return
        }
        let before = surfaces.events.filter { $0 == .shown(.mainWindow) }.count

        // Act
        let handled = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        open.window.showLastState()
        let after = surfaces.events.filter { $0 == .shown(.mainWindow) }.count
        await open.close()

        // Assert
        #expect(handled)
        #expect(after == before + 2)
    }

    /// Prompts over the far displays for a run that asks for the built-in display, the app hidden as `hidden` says (nil
    /// while it shows), queued sheets looked for among `holders`; their sheets begin on the window itself, which records
    /// them (`OrderRecordingWindow`).
    static func prompts(hidden: HiddenApp? = nil, holders: [NSWindow] = []) -> SheetPrompts {
        SheetPrompts(sheets: AppKitSheets(), windows: PromptWindows(screen: farPlacement(), hiddenApp: { hidden }, sheetHolders: { holders }))
    }

    /// A question, a question with an option, a message, New Message's and Forward…'s prompts asked on a window that
    /// is ordered out (closed, or never shown) while the run asks for the built-in display: before each prompt's sheet
    /// begins, the window is placed on the built-in display and brought forward, so AppKit never runs the sheet as a
    /// window of its own on the main display. No question is cancelled: each waits on its sheet for the user.
    @Test func aPromptOnAnOrderedOutWindowBringsItForwardPlacedBeforeItsSheetBegins() throws {
        // Arrange
        let window = Self.recorder()
        let prompts = Self.prompts()
        let option = ConfirmationOption(title: "Leave conversations", line: "", isOn: false)
        var answers: [String] = []

        // Act
        prompts.confirm(AccountSheetEndingTests.question, on: window) { answers.append("\($0)") }
        prompts.confirm(AccountSheetEndingTests.question, option: option, on: window) { answer, _ in answers.append("\(answer)") }
        prompts.inform("The file was not sent.", on: window)
        prompts.askForLink(text: "", on: window) { answers.append("\($0)") }

        // Assert
        #expect(window.orderedAt == Array(repeating: Self.farOnBuiltin, count: 4))
        #expect(window.sheetsBegun == [1, 2, 3, 4])
        #expect(answers.isEmpty)
    }

    /// A window in the Dock, a window that was on screen when the app hid and a window on screen are left where they
    /// are: a prompt's sheet begins on each as it is (on a miniaturised or hidden window it waits and shows when the
    /// window comes back), and none of them is moved or brought forward.
    @Test func aPromptLeavesAMiniaturisedAHiddenAndAShownWindowWhereTheyAre() {
        // Arrange
        let miniaturised = Self.recorder()
        miniaturised.saysMiniaturised = true
        let hidden = Self.recorder()
        let shown = Self.recorder()
        shown.saysOnScreen = true

        // Act
        Self.prompts().inform("The file was not sent.", on: miniaturised)
        Self.prompts(hidden: HiddenApp { $0 === hidden }).inform("The file was not sent.", on: hidden)
        Self.prompts().inform("The file was not sent.", on: shown)

        // Assert
        #expect(miniaturised.orderedAt.isEmpty && miniaturised.sheetsBegun == [0] && miniaturised.frame == Self.farOnExternal)
        #expect(hidden.orderedAt.isEmpty && hidden.sheetsBegun == [0] && hidden.frame == Self.farOnExternal)
        #expect(shown.orderedAt.isEmpty && shown.sheetsBegun == [0])
    }

    /// While the app is hidden, a window that was closed before the hide is placed on the built-in display before a
    /// prompt's sheet begins on it, and is not ordered front (the app is hidden); a window that was on screen at the hide
    /// is not moved.
    @Test func aPromptOnAWindowClosedBeforeTheAppHidPlacesItWithoutShowingIt() {
        // Arrange
        let closed = Self.recorder()
        let wasShown = Self.recorder()
        let prompts = Self.prompts(hidden: HiddenApp { $0 === wasShown })

        // Act
        prompts.inform("The file was not sent.", on: closed)
        prompts.inform("The file was not sent.", on: wasShown)

        // Assert
        #expect(closed.frame == Self.farOnBuiltin)
        #expect(closed.orderedAt.isEmpty && closed.sheetsBegun == [0])
        #expect(wasShown.frame == Self.farOnExternal)
    }

    /// A message asked on a sheet still queued behind another sheet of an ordered-out window (no sheet parent yet)
    /// brings that window forward, placed on the built-in display; the queued sheet is neither moved nor ordered front
    /// on its own, and the message's sheet begins on it.
    @Test func aPromptOnAQueuedSheetBringsForwardTheWindowItWasBegunOn() {
        // Arrange
        let window = Self.recorder()
        let shownSheet = Self.recorder()
        let queued = Self.recorder()
        window.saysSheets = [shownSheet, queued]

        // Act
        Self.prompts(holders: [shownSheet, window, queued]).inform("The room could not be changed.", on: queued)

        // Assert
        #expect(window.orderedAt == [Self.farOnBuiltin])
        #expect(queued.orderedAt.isEmpty && queued.frame == Self.farOnExternal)
        #expect(queued.sheetsBegun == [0])
    }

    /// A message asked on a sheet (a room's details) whose window is ordered out brings forward that window, placed on
    /// the built-in display, never the sheet on its own; the message's sheet then begins on the details sheet.
    @Test func aPromptOnASheetBringsForwardTheWindowTheSheetIsOn() {
        // Arrange
        let window = Self.recorder()
        let details = Self.recorder()
        details.saysSheetOf = window

        // Act
        Self.prompts().inform("The room could not be changed.", on: details)

        // Assert
        #expect(window.orderedAt == [Self.farOnBuiltin])
        #expect(details.orderedAt.isEmpty)
        #expect(details.sheetsBegun == [0])
    }

    /// The main window, closed and ordered out, comes forward for a prompt through its controller's `showWindow(_:)`,
    /// which opens a closed window (it makes the window key and orders it front), once it is placed on the built-in
    /// display; a window without a controller is ordered front without being made key.
    @Test func aPromptOnTheClosedMainWindowShowsItThroughItsControllerPlacedFirst() throws {
        // Arrange
        let scene = try AppScene()
        let window = Self.recorder()
        let controller = Self.mainWindow(of: scene, showing: window)
        let plain = Self.recorder()

        // Act
        Self.prompts().inform("The account is not signed in.", on: window)
        Self.prompts().inform("The account is not signed in.", on: plain)

        // Assert
        #expect(controller.window === window)
        #expect(window.orderedAt == [Self.farOnBuiltin])
        #expect(window.orderedBy == ["makeKeyAndOrderFront"])
        #expect(window.sheetsBegun == [1])
        #expect(plain.orderedBy == ["orderFront"])
    }

    /// A prompt on a closed window that has a controller shows the window through the controller's `showWindow(_:)`,
    /// with the window already placed on the built-in display, never by ordering the window front itself.
    @Test func aPromptOnAClosedWindowWithAControllerGoesThroughTheControllersShow() {
        // Arrange
        let window = Self.recorder()
        let controller = ShownFrameRecorder(window: window)

        // Act
        Self.prompts().inform("The account is not signed in.", on: window)

        // Assert
        #expect(controller.shownAt == [Self.farOnBuiltin])
        #expect(window.orderedBy.isEmpty)
        #expect(window.sheetsBegun.count == 1)
    }

    /// The account's details sheet, begun after a read, brings its window forward placed on the built-in display when
    /// the window was closed meanwhile, before the sheet begins on it.
    @Test func theDetailsSheetBringsItsClosedWindowForwardPlacedBeforeItBegins() {
        // Arrange
        let scope = AccountUIScope(
            account: Self.account, prompts: ScriptedPrompts(), presentation: .onScreen, tasks: ModelTasks(), screen: Self.farPlacement(),
            windows: PromptWindows(screen: Self.farPlacement()))
        let window = Self.recorder()
        let details = SheetWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        details.isReleasedWhenClosed = false

        // Act
        let entry = scope.attach(details, to: window, as: .detailsSheet) {}

        // Assert
        #expect(entry != nil)
        #expect(window.orderedAt == [Self.farOnBuiltin])
        #expect(window.sheetsBegun == [1])
    }
}

/// A window that records its frame each time it is asked to go on screen and never reaches the window server: every
/// way of ordering it front is overridden and none calls AppKit's, and so is beginning a sheet on it. `center()` puts
/// it at `centredFrame` (AppKit's own reads the Mac's displays), and AppKit's frame saves are recorded instead of
/// written to the defaults. It says it is ordered out (`isVisible` false) unless a test makes it say it is on screen,
/// in the Dock, or a sheet of another window.
final class OrderRecordingWindow: NSWindow {
    /// The window's frame each time it was asked to go on screen, oldest first.
    private(set) var orderedAt: [CGRect] = []
    /// Whether it says it is on screen (`isVisible`); it never is.
    var saysOnScreen = false
    /// Whether it says it is in the Dock (`isMiniaturized`).
    var saysMiniaturised = false
    /// The window it says it is a sheet of (`sheetParent`).
    var saysSheetOf: NSWindow?
    /// The sheets it says it holds, shown then queued (`sheets`).
    var saysSheets: [NSWindow] = []
    /// The call that asked it to go on screen each time, oldest first.
    private(set) var orderedBy: [String] = []
    /// For each sheet begun on it, oldest first, how many times the window had been asked to go on screen by then.
    private(set) var sheetsBegun: [Int] = []
    /// Where `center()` puts the window; it stays where it is when nil.
    var centredFrame: CGRect?
    /// How many times it was centred.
    private(set) var centred = 0
    /// The names a frame save was asked for (frame autosave), oldest first.
    private(set) var saves: [String] = []

    /// `saysOnScreen`.
    override var isVisible: Bool {
        saysOnScreen
    }

    /// `saysMiniaturised`.
    override var isMiniaturized: Bool {
        saysMiniaturised
    }

    /// `saysSheetOf`.
    override var sheetParent: NSWindow? {
        saysSheetOf
    }

    /// `saysSheets`.
    override var sheets: [NSWindow] {
        saysSheets
    }

    /// Moves the window to `centredFrame`.
    override func center() {
        centred += 1
        if let centredFrame {
            setFrame(centredFrame, display: false)
        }
    }

    /// Records the frame instead of ordering the window.
    override func makeKeyAndOrderFront(_ sender: Any?) {
        orderedAt.append(frame)
        orderedBy.append("makeKeyAndOrderFront")
    }

    /// Records the frame instead of ordering the window.
    override func orderFront(_ sender: Any?) {
        orderedAt.append(frame)
        orderedBy.append("orderFront")
    }

    /// Records the frame instead of ordering the window.
    override func orderFrontRegardless() {
        orderedAt.append(frame)
        orderedBy.append("orderFrontRegardless")
    }

    /// Records the frame instead of ordering the window in; ordering it out does nothing.
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWindow: Int) {
        if place != .out {
            orderedAt.append(frame)
            orderedBy.append("order")
        }
    }

    /// Records the save instead of writing it.
    override func saveFrame(usingName name: NSWindow.FrameAutosaveName) {
        saves.append(name)
    }

    /// Records that a sheet began instead of beginning it.
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheetsBegun.append(orderedAt.count)
    }
}

/// A window controller that records its window's frame each time it is asked to show it, and never shows it.
final class ShownFrameRecorder: NSWindowController {
    /// The window's frame at each show, oldest first.
    private(set) var shownAt: [CGRect] = []

    /// Records the frame instead of showing the window.
    override func showWindow(_ sender: Any?) {
        shownAt.append(window?.frame ?? .null)
    }
}
