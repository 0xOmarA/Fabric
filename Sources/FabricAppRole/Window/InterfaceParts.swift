package import AppKit
package import FabricCore
package import FabricPlatform
package import FabricPresentation
package import FabricRuntime
package import FabricUI
package import Foundation

/// The AppKit side of the app role's composition: where frames come from, whether windows go on screen, the log
/// exporter and file panels, how the app is brought forward, where launch milestones go, how browser sheets open, how
/// commands ask the user, where the window keeps its own settings and the call media engine. Production fills it from
/// the running application; in-process tests keep windows off screen and drive frames by hand, so the launch path,
/// navigation and menus they check are the production code (ES E8: AppKit lays out and builds accessibility trees in
/// process without showing anything).
///
/// `time` is the role's one `TimeSource`, the same one `AppSystem.time` carries (backbone 3.7): every form, banner,
/// sheet and engine the window builds times its waits on it, so a test that drives a manual clock drives them all.
@MainActor
package struct InterfaceParts {
    /// Makes a window's frame source.
    package let frames: any FrameSourceMaking
    /// Whether windows, panels and sheets are ordered on screen or recorded off screen.
    package var presentation: SurfacePresentation
    /// The display the window's windows are placed on before they show (`WindowScreenPlacement`): the process's by
    /// default; a test that puts the window's show paths on screen gives the displays it places over.
    package var screen: WindowScreenPlacement
    /// Writes the log file of Export Logs.
    package let exporter: any LogExporting
    /// The save panel of Export Logs.
    package let chooser: any FileChoosing
    /// The Share submenu over a file (DESIGN.md 3.26.3): the system's sharing services, or a test's stand-in, where
    /// nothing opens.
    package let sharing: any FileSharing
    /// The open panels of the composer's Photos… and Files…: AppKit's, or a suite's folder (`FileChoiceSource`).
    package var panels: FilePanels
    /// Brings the app forward after a navigation.
    package let activator: any ApplicationActivating
    /// Where launch milestones go.
    package let recording: any LaunchRecording
    /// The clocks of the window's forms, banners, sheets and call media, and the activity their tasks are counted in.
    package let time: TimeSource
    /// The continuous clock of the attention facts and pointer holds: `TimeSourceInstantClock(time)` in production.
    package let clock: any InstantClock
    /// The wall clock echo stamps and the transcript's day are read from (DESIGN C40, C45): the Mac's clock
    /// (`WallEchoClock`) in production; by default the wall time at build moved on by `clock`, so a manual clock drives it.
    package let echoClock: any EchoClock
    /// The locale texts are formatted in.
    package let locale: Locale
    /// Opens the system browser sheet of OAuth and single sign-on.
    package let webSessions: any WebAuthSessionStarting
    /// Where an opened web link goes: the default browser, or a test copy's recorder.
    package let links: any ExternalLinkOpening
    /// Asks the questions of the window's commands.
    package let prompts: any WindowPrompting
    /// Where the window's sheets begin and which window holds them: AppKit's in the running app, a stand-in queue in a
    /// test, which the window reads to know a sheet is up (DESIGN.md 3.29.2's "Under a sheet").
    package let sheets: any WindowSheets
    /// The window's own settings (the text size).
    package let preferences: any WindowPreferences
    /// Applies the color mode to the running application. In-process tests can record the choice in isolation.
    package var applyAppearance: (AppAppearancePreference) -> Void = { _ in }
    /// Whether the message boxes show the formatting bar (Aa, DESIGN.md 3.11.7): one choice for every box of every window
    /// built over these parts, read from `preferences` and kept there at each change, so a change in one window's box
    /// shows at once in every other window's and comes back after a relaunch.
    package let formatting: ComposerFormattingPreference
    /// The sticker picker's Recents (DESIGN.md C57): the last stickers sent from this Mac, one list for every window,
    /// kept in the preferences.
    package let recentStickers: StickerRecents
    /// The process's call media engine, made on first use.
    package let calls: any CallMediaMaking
    /// Where the window's alert sounds go: the Mac's output device in the shipping app (`SystemAlertSounds`), a recorder
    /// everywhere else. It has no default: a composition that leaves it out does not compile, so none goes silent, or
    /// loud, unnoticed.
    package let sounds: any AlertSounding
    /// The Mac's cameras, capture permissions and the verification sheet's camera: the Mac's in the shipping app
    /// (`CaptureParts.system()`), stand-ins in a suite bundle and in every test. No default, as for `sounds`.
    package let capture: CaptureParts
    /// Opens the System Settings panes the banners' and the Settings panes' fixes name.
    package let systemSettings: any SystemSettingsOpening
    /// The Mac's time zone and its changes, which Settings' own profile keeps a shared `m.tz` current from.
    package let timeZone: SystemTimeZone
    /// Each conversation's switches that are settings of this Mac: Send Read Receipts and Show Joins and Leaves.
    package let conversations: ConversationPreferences
    /// Whether Fabric is the active application, which the ring mirror follows (DESIGN.md 3.25.3).
    package let appActivity: any AppActivitySource
    /// Where the window's VoiceOver notifications and announcements go (ES 1.8.9): the system's accessibility clients in
    /// production, a recorder in tests, which count what a screen reader would have spoken (DESIGN.md 3.20.7).
    package let poster: any AccessibilityPosting
    /// Whether VoiceOver runs, read before each announcement the window makes (DESIGN.md 3.32.6: announcements go out only
    /// while it runs): the workspace's in production; a test says.
    package let screenReader: any ScreenReaderStatus
    /// Where the window's attention publisher reads the window, session and input facts from: as observed, or the
    /// stand-in of a test copy started with `FABRIC_SUITE_ATTENTION` (the same one the process's input idle source reads).
    package let attention: AttentionReading

    /// The bundled `fabric-mcp` helper's path (agent access 3.9), which Settings › Agents names and copies: this bundle's
    /// in the running app, a fixed path in renders.
    package let agentHelperPath: String
    /// The accessibility display settings Fabric's own drawing follows (Increase Contrast, Reduce Transparency): the
    /// system's in the running app, values a test or render injects otherwise.
    package var displayOptions: DisplayOptionsSource
    /// The theme the window's windows draw with (DESIGN.md 2.7.6): the process's, which every view reads, in the running
    /// app. A test process holds many compositions side by side, so a test composition keeps one of its own, and a theme
    /// one composition chooses never reaches the drawing of another's window.
    package var runningTheme: RunningTheme = .shared
    /// The app's keyboard assignments, or a private set for a composition with its own settings.
    package var shortcutBindings: ShortcutBindings = .shared
    /// Whether the window offers the activity line choices (DESIGN 3.8.8): Settings' section, a conversation's Activity
    /// Settings' section and View › Show Joins and Leaves (which turns Settings' choice for people joining and leaving).
    /// On: the message list and the sidebar follow the choices. A test composition may turn it off.
    package var activityLinesOffered = true
    /// Whether the window offers a conversation's own activity line choices (DESIGN 3.8.8.5): the details' Activity row
    /// and its sheet, and the one-time carry-over of the old per-conversation Show Joins and Leaves switches, whose
    /// stored values stay untouched while it is off. On; a test composition may turn it off.
    package var conversationActivityOffered = true
    /// The most stored rows a conversation's window grows to while they draw too few rows: a test copy's
    /// `FABRIC_SUITE_WINDOW_CAP`; nil, as in the shipping app, keeps `TimelineRows.storedCap`.
    package var storedRowCap: Int?
    /// The size the main window opens at: a test copy's `FABRIC_SUITE_WINDOW_SIZE`; nil, as in the shipping app, keeps
    /// the default.
    package var windowSize: CGSize?
    /// Where the window hears that a menu began or ended tracking (`NSMenu.didBeginTrackingNotification`), to register
    /// it with the scopes of the accounts it names: the default center, where AppKit posts them, in the running app,
    /// which has one window. A test process holds many compositions side by side; each gets a center of its own there,
    /// so a menu one composition opens is never registered, and never ended, by another composition's window.
    package let menuTracking: NotificationCenter
    /// Where an app-modal session the window starts from a task begins: a run-loop turn of its own (`RunLoopQuitTurn`),
    /// so the main actor's work goes on while it shows (`QuitModalStart`); a test's recorder.
    package let modalTurn: any QuitStarting

    /// The helper of the bundle the process runs from.
    package static var bundledAgentHelper: String {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/fabric-mcp").path(percentEncoded: false)
    }

    /// Parts from their values; the window posts to the system's accessibility clients while VoiceOver runs unless `poster`
    /// and `screenReader` say otherwise.
    package init(
        frames: any FrameSourceMaking, presentation: SurfacePresentation, exporter: any LogExporting, chooser: any FileChoosing,
        activator: any ApplicationActivating, recording: any LaunchRecording, time: TimeSource, clock: any InstantClock, locale: Locale,
        webSessions: any WebAuthSessionStarting, prompts: any WindowPrompting, preferences: any WindowPreferences,
        calls: any CallMediaMaking, systemSettings: any SystemSettingsOpening, timeZone: SystemTimeZone,
        conversations: ConversationPreferences = .memory(), appActivity: any AppActivitySource = ApplicationActivity(),
        poster: any AccessibilityPosting = SystemAccessibilityPoster(), screenReader: any ScreenReaderStatus = SystemScreenReaderStatus(),
        agentHelperPath: String = InterfaceParts.bundledAgentHelper,
        echoClock: (any EchoClock)? = nil, displayOptions: DisplayOptionsSource? = nil, sounds: any AlertSounding, capture: CaptureParts,
        sheets: any WindowSheets = AppKitSheets(), screen: WindowScreenPlacement = .process, menuTracking: NotificationCenter = .default,
        panels: FilePanels = .system, attention: AttentionReading = .observed, links: any ExternalLinkOpening = SystemLinkOpener(), callSurfaces: SurfaceDisplay = .onScreen,
        sharing: any FileSharing = SystemFileSharing(), modalTurn: any QuitStarting = RunLoopQuitTurn()
    ) {
        self.modalTurn = modalTurn
        self.sharing = sharing
        self.links = links
        self.attention = attention
        self.panels = panels
        self.callSurfaces = callSurfaces
        self.menuTracking = menuTracking
        self.screen = screen
        self.sounds = sounds
        self.capture = capture
        self.sheets = sheets
        self.agentHelperPath = agentHelperPath
        let options = displayOptions ?? DisplayOptionsSource.system()
        options.animatedImagePreference = preferences.animatedImagePreference
        self.displayOptions = options
        self.echoClock = echoClock ?? InstantEchoClock(clock: clock)
        self.frames = frames
        self.presentation = presentation
        self.exporter = exporter
        self.chooser = chooser
        self.activator = activator
        self.recording = recording
        self.time = time
        self.clock = clock
        self.locale = locale
        self.webSessions = webSessions
        self.prompts = prompts
        self.preferences = preferences
        formatting = ComposerFormattingPreference(
            shown: preferences.formattingBarShown, skinTone: EmojiSkinTone(rawValue: preferences.emojiSkinTone) ?? .none,
            keep: { shown in preferences.formattingBarShown = shown }, keepSkinTone: { tone in preferences.emojiSkinTone = tone.rawValue },
            spelling: ComposerSpellingPreference(choices: preferences.composerSpelling) { choices in preferences.composerSpelling = choices })
        recentStickers = StickerRecents(stored: preferences.recentStickers) { stored in preferences.recentStickers = stored }
        self.calls = calls
        self.systemSettings = systemSettings
        self.timeZone = timeZone
        self.conversations = conversations
        self.appActivity = appActivity
        self.poster = poster
        self.screenReader = screenReader
        (prompts as? SheetPrompts)?.emojiPreferences = formatting
    }

    /// How call windows and ring panels go on screen when the windows do (`AppDevices.callSurfaces`).
    package var callSurfaces: SurfaceDisplay

    /// Whether and how call windows and ring panels go on screen.
    package var callDisplay: SurfaceDisplay {
        switch presentation {
        case .onScreen: callSurfaces
        case .offscreen: .held
        }
    }

    /// The running application's parts on the role's clocks `time`: display links (timed by a bench scenario's meter when
    /// one runs), windows on screen on the display the run asks for (`WindowScreenPlacement.process`), the prompts as
    /// sheets that bring an ordered-out window forward there first (`PromptWindows`), the unified log (merged with the
    /// agent's through the data root `paths` for a user who is not an administrator), the browser session `browser`
    /// opens (the system's in the shipping app); calls, alert sounds and capture devices on `devices`, the Mac's own in
    /// the shipping app and silent stand-ins in a suite bundle; every request for a file through `files`, the system
    /// panels in the shipping app; the window's attention facts through `attention`, as observed unless a test copy's
    /// stand-in replaces them; the activator follows `activation`; a conversation's window grows to `storedRowCap` stored
    /// rows, the shipped cap when nil; the main window opens at `windowSize`, the default when nil.
    package static func production(
        recording: any LaunchRecording, frames: any FrameSourceMaking, time: TimeSource, devices: AppDevices, paths: FabricPaths,
        browser: AppBrowser = .system, files: FileChoiceSource = .panels, attention: AttentionReading = .observed,
        activation: AppActivationChoice = .activates, links: AppLinkOpening = .system, storedRowCap: Int? = nil,
        windowSize: CGSize? = nil
    ) -> InterfaceParts {
        let screen = WindowScreenPlacement.process
        let panels = files.panels
        let logs = AppLogExport(folder: LogExportFolder(paths: paths), source: OSLogExporter(), signals: DistributedProcessSignals(), time: time)
        var parts = InterfaceParts(
            frames: frames, presentation: .onScreen, exporter: AppLogExporter(logs), chooser: PanelFileChooser(panels: panels),
            activator: SystemActivation(choice: activation), recording: recording, time: time, clock: TimeSourceInstantClock(time), locale: .autoupdatingCurrent,
            webSessions: browser.sessionStarter(), prompts: SheetPrompts(windows: .running(screen: screen)),
            preferences: DefaultsWindowPreferences(defaults: .standard),
            calls: WebRTCMedia(time: time, configuration: devices.callMedia), systemSettings: WorkspaceSettingsOpener(),
            timeZone: .system, conversations: .standardDefaults(), appActivity: ApplicationActivity(reading: attention), echoClock: WallEchoClock(clock: TimeSourceInstantClock(time)),
            sounds: devices.alertSounds(), capture: devices.capture(), screen: screen, panels: panels, attention: attention, links: links.opener(), callSurfaces: devices.callSurfaces)
        parts.storedRowCap = storedRowCap
        parts.windowSize = windowSize
        parts.applyAppearance = { mode in
            NSApplication.shared.appearance = switch mode {
            case .auto: nil
            case .dark: NSAppearance(named: .darkAqua)
            case .light: NSAppearance(named: .aqua)
            }
        }
        return parts
    }
}

/// Makes the frame source of a window (ES 1.8.3).
@MainActor
package protocol FrameSourceMaking: AnyObject {
    /// A paused frame source over `window`.
    func makeSource(for window: NSWindow) -> any FrameSource
}

/// The display link of the window.
package final class DisplayLinkFrames: FrameSourceMaking {
    /// The factory.
    package init() {}

    /// `DisplayLinkFrameSource` over `window`.
    package func makeSource(for window: NSWindow) -> any FrameSource {
        DisplayLinkFrameSource(window: window)
    }
}

/// The window's display link as every bundle has it, and beside it a second display link that times every refresh of
/// the window's display (`FrameWatch`): only a suite bundle that asks for it (`FABRIC_SUITE_FRAMES=watched`,
/// `SuiteFramesChoice.watchedDisplay`), so row I2 can read frame time from the unified log without a tool that attaches
/// to the process. The window's own source still pauses when it has nothing to draw; the watch never pauses.
package final class WatchedDisplayLinkFrames: FrameSourceMaking {
    /// One watch per window, kept for the window's life.
    private var watches: [FrameWatch] = []

    /// The factory.
    package init() {}

    /// `DisplayLinkFrameSource` over `window`, and a watch on its display.
    package func makeSource(for window: NSWindow) -> any FrameSource {
        watches.append(FrameWatch(window: window))
        return DisplayLinkFrameSource(window: window)
    }
}

/// A timer for each window (`TimerFrameSource`), whether or not a display shows it: only a suite bundle that asks for it
/// (`FABRIC_SUITE_FRAMES=timer`, `SuiteFramesChoice`).
package final class TimerFrames: FrameSourceMaking {
    /// The clocks the timers run on.
    private let time: TimeSource

    /// The factory over `time`.
    package init(time: TimeSource) {
        self.time = time
    }

    /// A paused `TimerFrameSource`.
    package func makeSource(for window: NSWindow) -> any FrameSource {
        TimerFrameSource(time: time)
    }
}

extension SuiteFramesChoice {
    /// The frame sources of the choice: the window's display link, or a timer on `time`.
    package func sources(time: TimeSource) -> any FrameSourceMaking {
        switch self {
        case .display: DisplayLinkFrames()
        case .timer: TimerFrames(time: time)
        case .watchedDisplay: WatchedDisplayLinkFrames()
        }
    }

    /// The source's name in the log.
    package var name: String {
        switch self {
        case .display: "the display link"
        case .timer: "a timer (suite setting)"
        case .watchedDisplay: "the display link, every refresh timed (suite setting)"
        }
    }
}

/// Brings the app forward with `NSApp.activate()` and, when macOS leaves another app frontmost, bounces the Dock tile
/// once (`requestUserAttention(.informationalRequest)`), the W0-3 fallback order of PN 0.3. A test copy whose run asks
/// never to take the person's focus (`AppActivationChoice.withinApp`) does neither: the destination's window is brought
/// forward within the app by its caller, and the person's keyboard, menu bar and Dock stay as they were.
package final class SystemActivation: ApplicationActivating {
    /// Whether the app may activate itself.
    package let choice: AppActivationChoice
    /// The application activated: the running one, or a test's recorder.
    private let application: any ActivatableApplication
    /// Where a quit the app asks for begins: a run-loop turn of its own (`RunLoopQuitTurn`), or a test's recorder.
    package let quitTurn: any QuitStarting

    /// An activator that follows `choice`, on `application`, starting a quit on `quitTurn`.
    package init(
        choice: AppActivationChoice = .activates, application: any ActivatableApplication = NSApplication.shared,
        quitTurn: any QuitStarting = RunLoopQuitTurn()
    ) {
        self.choice = choice
        self.application = application
        self.quitTurn = quitTurn
    }

    /// `NSApplication.terminate`, the Quit menu item's action, on a run-loop turn of its own: the delegate is asked, and
    /// the quit sheet may ask first. The request comes from a main-actor task (the agent passed on a quit), a job of the
    /// main queue, inside which the delegate's later reply could never run (`RunLoopQuitTurn`).
    package func requestQuit() {
        let application = application
        quitTurn.start {
            application.terminate(nil)
        }
    }

    /// Activates; asks for attention on the next turn of the run loop if the app is still not active.
    package func activateForDestination() {
        guard case .activates = choice else {
            Log.ui.info("a destination was shown without activating: the run asks never to take the focus")
            return
        }
        let application = application
        application.activate()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if !application.isActive {
                    _ = application.requestUserAttention(.informationalRequest)
                }
            }
        }
    }
}

/// The application an activator brings forward: AppKit's, or a test's recorder.
@MainActor
package protocol ActivatableApplication: AnyObject {
    /// Whether the app is the active one.
    var isActive: Bool { get }
    /// Activates the app.
    func activate()
    /// Bounces the Dock tile.
    func requestUserAttention(_ requestType: NSApplication.RequestUserAttentionType) -> Int
    /// Asks to quit, as the Quit menu item does.
    func terminate(_ sender: Any?)
}

/// AppKit's application.
extension NSApplication: ActivatableApplication {}
