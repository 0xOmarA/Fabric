internal import AppKit
internal import FabricCore
internal import FabricUI
internal import QuartzCore
internal import os

/// The probe shell of DESIGN.md 4.2 (W14.16): a real window, shown on screen, built from W14.16's own field, list
/// wash, cards and glass pieces and the production window's toolbar (`MainToolbar` and its band, 3.3.2) with 5.2's
/// fictional content and no account or network, so `GlassShellChecks` can capture it through `FabricTestDriver` and
/// run `GlassScreenCheck`'s nine items, the on-screen probes and the band's own checks.
///
/// It records `glassShellShown` once the window is visible (its `occlusionState` holds `.visible`) with the window
/// number and the frames and expected colours the check compares the capture with, and `glassShellChanged` after each
/// command of `ProbeChannel.glass(of:)`, once the command's own condition holds and two display-link frames have
/// ticked after it: every wait is on a signal (a notification, the window's state, a frame), never on time.
/// `appearance` (`light`, `dark`), `sidebar` (`shown`, `hidden`), `fullScreen` (`on`, `off`), `notKey` and `key` (a
/// helper panel takes and gives back key), `override` (`reduceTransparency=on`, `increaseContrast=on`, comma-separated,
/// or `none`: the app's own accessibility overrides, as the design harness renders them, never the system's
/// settings), `settle` (`reduceTransparency=on`, `increaseContrast=off`, `glassTint=1`, `sidebarSize=small`,
/// comma-separated: what the system must report before the facts are taken), `resize` (a width),
/// `awaitFrame` (the window's screen frame before a gesture: waits
/// until the frame differs or the window is miniaturized), `restoreFrame` (a screen frame to put the window back to),
/// `break` (a `ShellBreakage`: the deliberate breakage of one probe's subject for its broken run, kept until the shell
/// quits) and `quit`. The shell activates itself at launch and for `fullScreen`, `key` and `restoreFrame` only while
/// the run does not ask for the built-in display (`ProbeFocus`); the checks that send those commands are skipped while
/// it does (`.takesFocus`).
///
/// The shell never changes a system-wide setting and opens no window but its own and its helper panel, both on the
/// built-in display under `FABRIC_WINDOW_SCREEN=builtin` (product owner 2026-11-09): Reduce Transparency, Increase
/// Contrast, the glass tint and the sidebar icon size are the Mac's as they are, which the facts report, and the other
/// accessibility forms come from the `override` command, which sets the shell's own display options and appearance.
@MainActor
struct GlassShellRole {
    /// Where records go.
    let recorder: ProbeRecorder
    /// The probe bundle's identifier, which names its channels.
    let bundleIdentifier: String

    /// Shows the shell and serves its commands until `quit`.
    func run() async -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let shell = GlassShell()
        let recorder = self.recorder
        let commands = DistributedListener(name: ProbeChannel.glass(of: bundleIdentifier)) { userInfo in
            shell.perform(ShellCommand(userInfo["command"] ?? "", argument: userInfo["argument"])) { values in
                recorder.record(.glassShellChanged, token: userInfo["token"], values: values)
            }
        }
        shell.onFirstVisible = { values in
            recorder.record(.glassShellShown, values: values)
        }
        let locks = DistributedListener(name: Notification.Name("com.apple.screenIsLocked")) { _ in
            recorder.record(.glassShellLocked)
        }
        if ShellScreen.isLocked {
            recorder.record(.glassShellLocked)
        }
        shell.show()
        ProbeFocus.activate()
        await ProbeRunLoop.run(application, performing: ProbeJobs(), keepingAlive: [shell, commands, locks])
    }
}

/// Whether the login session's screen is locked now, from the window server's session dictionary (as the test
/// driver's `ScreenLockCheck` reads it).
enum ShellScreen {
    /// True while `CGSSessionScreenIsLocked` is set.
    static var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? Bool) == true || (session?["CGSSessionScreenIsLocked"] as? Int) == 1
    }
}

/// Where the shell shows its windows: with `FABRIC_WINDOW_SCREEN=builtin` (the machine queue's setting, passed on by
/// the glass checks; `WindowScreenRequest`, read as `ProbeWindowScreen` reads it for every UI role of the probe) and the
/// Mac's built-in display connected beside another, on the built-in display, so the on-screen check never draws on the
/// owner's external display; otherwise where AppKit puts them, the main screen. The probe's `WindowScreenWatch` keeps
/// them there afterwards.
@MainActor
enum ShellPlacement {
    /// The `FABRIC_WINDOW_SCREEN` the shell was started with, or took on from the suite's results folder, if any.
    static var asked: String? {
        ProbeWindowScreen.environment()[WindowScreenRequest.variable]
    }

    /// The built-in display when the run asks for it and it is connected beside another, nil otherwise.
    static func screen() -> NSScreen? {
        WindowScreenRequest.asksForBuiltin(ProbeWindowScreen.environment()) ? builtinBeside() : nil
    }

    /// The built-in display when it is connected beside another display, nil otherwise.
    static func builtinBeside() -> NSScreen? {
        let screens = NSScreen.screens
        return screens.count > 1 ? screens.first(where: isBuiltin) : nil
    }

    /// Whether `screen` is the Mac's built-in display.
    static func isBuiltin(_ screen: NSScreen) -> Bool {
        PlacementScreen.isBuiltin(screen)
    }

    /// A window of `size` centred across `visible` with its title bar at the top of it, below the menu bar.
    static func frame(of size: CGSize, on visible: CGRect) -> CGRect {
        CGRect(x: (visible.midX - size.width / 2).rounded(), y: visible.maxY - size.height, width: size.width, height: size.height)
    }
}

/// The shell's window and its pieces.
@MainActor
final class GlassShell: NSObject {
    /// The window, 1440 x 900, with the transparent compact toolbar of 2.9.10.
    let window: NSWindow
    /// The display options the shell's own drawing follows: the system's as they were when the shell started, with the
    /// `override` command's on top; the shell never changes the system's.
    let options = DisplayOptionsSource.fixed(.reading(.shared))
    /// Whether the window is dark (`appearance`).
    private var dark = false
    /// The accessibility forms the `override` command applies to the shell alone.
    private var overrides = ShellOverrides()
    /// The field state.
    let state: FieldState
    /// The root view.
    let field: FieldView
    /// The list pane's frost.
    let wash: ListWashView
    /// The conversation card.
    let card: FloatingCardView
    /// The rail's tiles.
    let rail = NSView()
    /// The header's facepile and actions capsules, in one container.
    let header = NSGlassEffectContainerView()
    /// The composer's glass and Send, in one container.
    let composer = NSGlassEffectContainerView()
    /// Send, tinted `primaryGreen` while there is something to send.
    let send = NSButton()
    /// The two jump pills, in one container.
    let pills = NSGlassEffectContainerView()
    /// The rows at the newest resting position, for the clearance item.
    var rows: [NSTextField] = []
    /// A source-list table at the default row size, whose effective size R15 reads.
    let rowTable = NSTableView(frame: CGRect(x: 8, y: 8, width: 40, height: 40))
    /// R2's backdrop: a solid patch the corner probe's glass sits on, so its shape shows against one colour.
    let cornerBackdrop = NSView(frame: CGRect(x: 720, y: 300, width: 220, height: 140))
    /// R2's glass, whose corners come from its `cornerConfiguration` alone; the `corners` breakage replaces it with one
    /// configured otherwise.
    var cornerProbe = CornerProbeGlass(frame: CGRect(x: 50, y: 40, width: 120, height: 60), radii: CornerProbeGlass.radii)
    /// The breakages applied so far (`break`), each kept until the shell quits.
    private var broken: Set<ShellBreakage> = []
    /// The list pane's rectangle before the `seam` breakage moved the wash, which the facts keep reporting.
    private var intendedPane: CGRect?
    /// The helper panel that takes key for the inactive item.
    let helper = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 120, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
    /// Called once with the shown record's values.
    var onFirstVisible: (([String: String]) -> Void)?
    /// The occlusion observation.
    private var occlusion: (any NSObjectProtocol)?
    /// Waits for each command's condition and the frames after it.
    private var frames: FrameWaiter?
    /// Full-screen transitions finished since the last `fullScreen` command: AppKit posts `didEnterFullScreen` and
    /// `didExitFullScreen` once a transition has finished, the signal the command waits for.
    private var fullScreenTransitions = 0
    /// The full-screen observations.
    private var fullScreenObservations: [any NSObjectProtocol] = []

    /// The production window's toolbar: the band.
    let toolbar = MainToolbar()
    /// Names the probe's toolbar field through the window's search controller.
    private lazy var searchField = SearchFieldController(field: toolbar.searchField)
    /// The resize observation, which gives the band the window's width as the shell does.
    private var resizeObservation: (any NSObjectProtocol)?

    /// R2's backdrop colour, a saturated blue no glass or card colour comes near.
    static let backdropColour = SRGBValue(hex: 0x1F4FD8)

    /// Builds the shell, not shown yet.
    override init() {
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        state = FieldState(options: options)
        field = FieldView(state: state, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        wash = ListWashView(state: state, field: field, frame: CGRect(x: 72, y: 40, width: 260, height: 852))
        card = FloatingCardView(options: options, frame: CGRect(x: 340, y: 40, width: 1092, height: 852))
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toolbar = toolbar.toolbar
        searchField.name(server: "example.org", user: nil)
        toolbar.history(ToolbarNavigation(back: .enabled, forward: .disabled))
        window.contentView = field
        field.autoresizingMask = [.width, .height]
        build()
        followWidth()
        resizeObservation = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followWidth()
            }
        }
        frames = FrameWaiter(view: field)
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            fullScreenObservations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.fullScreenTransitions += 1
                }
            })
        }
    }

    /// Lays the shell out: the rail on the field, the list pane, the card with its header capsules, rows, pills,
    /// composer and R2's corner probe.
    private func build() {
        field.addSubview(rail)
        rail.frame = CGRect(x: 0, y: 40, width: 72, height: 860)
        // The account tile first, its top 52 pt under the window's top edge (12 pt under the band), then the space
        // tiles on a 52 pt pitch; the rail's coordinates run up from its bottom.
        for index in 0..<4 {
            let y = rail.frame.height - 52 - 36 - CGFloat(index) * 52
            let tile = NSView(frame: CGRect(x: 18, y: y, width: 36, height: 36))
            tile.wantsLayer = true
            tile.layer?.cornerRadius = FabricMetric[.railTileRadius]
            tile.layer?.backgroundColor = FabricColor.color(index == 0 ? .accountTile : .railTileSelected).cgColor
            tile.identifier = .init(index == 0 ? "account-tile" : "rail-tile-\(index)")
            rail.addSubview(tile)
        }
        field.addSubview(wash)
        rowTable.style = .sourceList
        rowTable.rowSizeStyle = .default
        rowTable.alphaValue = 0
        wash.addSubview(rowTable)
        field.addSubview(card)
        card.autoresizingMask = [.width, .height]
        let content = card.contentView
        let facepile = glassCapsule(width: 84)
        let actions = glassCapsule(width: 90)
        facepile.frame.origin = CGPoint(x: 0, y: 0)
        actions.frame.origin = CGPoint(x: 84 + FabricMetric[.headerCapsuleGap], y: 0)
        let headerContent = NSView(frame: CGRect(x: 0, y: 0, width: 182, height: 28))
        headerContent.addSubview(facepile)
        headerContent.addSubview(actions)
        header.spacing = 0
        header.contentView = headerContent
        header.frame = CGRect(x: 1092 - 12 - 182, y: 852 - 8 - 28, width: 182, height: 28)
        content.addSubview(header)
        for (index, text) in ["Ava Chen  10:02 AM", "The renders are in the review folder.", "Ben Ortiz  10:04 AM", "Looks good to me."].enumerated() {
            let row = NSTextField(labelWithString: text)
            row.font = FabricFont.font(index % 2 == 0 ? .senderName : .messageBody)
            row.textColor = FabricColor.color(.bodyText)
            row.frame = CGRect(x: 68, y: 28 + 44 + FabricMetric[.historyEndGap] + CGFloat(3 - index) * 22, width: 600, height: 20)
            content.addSubview(row)
            rows.append(row)
        }
        let composerGlass = NSGlassEffectView(frame: CGRect(x: 0, y: 0, width: 1092 - 32 - 48, height: 44))
        composerGlass.cornerRadius = FabricMetric[.composerRadius]
        if #available(macOS 27.0, *) {
            composerGlass.effectIsInteractive = true
        }
        let placeholder = NSTextField(labelWithString: "Message design-review")
        placeholder.font = FabricFont.font(.composerText)
        placeholder.textColor = FabricColor.color(.placeholder)
        placeholder.frame = CGRect(x: 44, y: 12, width: 400, height: 20)
        let composerInner = NSView(frame: composerGlass.bounds)
        composerInner.addSubview(placeholder)
        composerGlass.contentView = composerInner
        send.image = FabricSymbol.image(SymbolUse(.paperplaneFill, 15))
        send.bezelStyle = .glass
        send.bezelColor = FabricColor.color(.primaryGreen)
        if #available(macOS 27.0, *) {
            send.tintProminence = .primary
        }
        send.frame = CGRect(x: composerGlass.frame.maxX + 4, y: 8, width: 40, height: 28)
        send.setAccessibilityLabel("Send")
        let composerContent = NSView(frame: CGRect(x: 0, y: 0, width: send.frame.maxX, height: 44))
        composerContent.addSubview(composerGlass)
        composerContent.addSubview(send)
        composer.spacing = 10
        composer.contentView = composerContent
        composer.frame = CGRect(x: FabricMetric[.composerSideInset], y: FabricMetric[.composerBottom], width: send.frame.maxX, height: 44)
        content.addSubview(composer)
        let pillContent = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        for (index, title) in ["↑ 27 new messages", "@ 2"].enumerated() {
            let pill = glassCapsule(width: index == 0 ? 170 : 60)
            pill.frame.origin = CGPoint(x: index == 0 ? 0 : 178, y: 0)
            let label = NSTextField(labelWithString: title)
            label.font = FabricFont.font(.jumpPill)
            label.textColor = FabricColor.color(.glassLabel)
            label.frame = CGRect(x: 12, y: 5, width: pill.frame.width - 24, height: 18)
            pill.contentView?.addSubview(label)
            pillContent.addSubview(pill)
        }
        pills.spacing = 0
        pills.contentView = pillContent
        pills.frame = CGRect(x: (1092 - 238) / 2, y: 852 - 78 - 8 - 28, width: 238, height: 28)
        content.addSubview(pills)
        cornerBackdrop.wantsLayer = true
        cornerBackdrop.layer?.backgroundColor = Self.backdropColour.color.cgColor
        cornerBackdrop.addSubview(cornerProbe)
        content.addSubview(cornerBackdrop)
    }

    /// Gives the band the conversation's leading edge (the list wash's trailing edge) and the window's width, as the
    /// main window's shell does.
    private func followWidth() {
        toolbar.band.contentLeading = wash.isHidden ? rail.frame.maxX : wash.frame.maxX
        toolbar.band.windowWidth = window.frame.width
    }

    /// A 28 pt glass capsule with a transparent button, as the header capsules and pills are built (2.9.2).
    private func glassCapsule(width: CGFloat) -> NSGlassEffectView {
        let glass = NSGlassEffectView(frame: CGRect(x: 0, y: 0, width: width, height: 28))
        glass.cornerRadius = 14
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        let inner = NSView(frame: glass.bounds)
        let button = NSButton(frame: glass.bounds)
        button.isBordered = false
        button.isTransparent = true
        inner.addSubview(button)
        glass.contentView = inner
        return glass
    }

    /// Orders the window in and records it once it is visible and a frame has ticked.
    func show() {
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window.occlusionState.contains(.visible), let report = self.onFirstVisible else {
                    return
                }
                self.onFirstVisible = nil
                self.frames?.wait(until: { true }) { _ in report(self.facts()) }
            }
        }
        if let screen = ShellPlacement.screen() {
            window.setFrame(ShellPlacement.frame(of: window.frame.size, on: screen.visibleFrame), display: false)
            helper.setFrameOrigin(CGPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    /// Performs one command and reports the facts once its condition holds and two frames have ticked after it.
    func perform(_ command: ShellCommand, report: @escaping ([String: String]) -> Void) {
        let condition: () -> Bool
        switch command {
        case .appearance(let dark):
            self.dark = dark
            let name = applyAppearance()
            condition = { [window] in window.effectiveAppearance.name == name }
        case .override(let next):
            overrides = next
            let name = applyAppearance()
            options.set(next.applied(to: .reading(.shared)))
            condition = { [window] in window.effectiveAppearance.name == name }
        case .sidebar(let shown):
            wash.isHidden = !shown
            followWidth()
            condition = { true }
        case .fullScreen(let on):
            fullScreenTransitions = 0
            if window.styleMask.contains(.fullScreen) != on {
                ProbeFocus.activate()
                window.makeKeyAndOrderFront(nil)
                window.toggleFullScreen(nil)
            } else {
                fullScreenTransitions = 1
            }
            condition = { [weak self] in
                guard let self else {
                    return false
                }
                return self.fullScreenTransitions > 0 && self.window.styleMask.contains(.fullScreen) == on
            }
        case .notKey:
            helper.makeKeyAndOrderFront(nil)
            condition = { [window, helper] in !window.isKeyWindow && helper.isKeyWindow }
        case .key:
            helper.orderOut(nil)
            ProbeFocus.activate()
            window.makeKeyAndOrderFront(nil)
            condition = { [window] in window.isKeyWindow }
        case .settle(let expectations):
            condition = { [weak self] in self.map { shell in expectations.allSatisfy(shell.holds) } ?? false }
        case .resize(let width):
            var frame = window.frame
            frame.origin.x += (frame.width - width) / 2
            frame.size.width = width
            window.setFrame(frame, display: true)
            condition = { [window] in abs(window.frame.width - width) < 0.5 }
        case .awaitFrame(let before):
            condition = { [window] in window.isMiniaturized || Self.screenFrame(of: window).distance(to: before) > 1 }
        case .restoreFrame(let frame):
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            if window.isZoomed {
                window.zoom(nil)
            }
            window.setFrame(Self.appKitFrame(fromScreen: frame), display: true)
            ProbeFocus.activate()
            window.makeKeyAndOrderFront(nil)
            condition = { [window] in !window.isMiniaturized && Self.screenFrame(of: window).distance(to: frame) < 1 }
        case .breakage(let breakage):
            apply(breakage)
            condition = { true }
        case .quit:
            NSApplication.shared.terminate(nil)
            return
        case .unknown:
            condition = { true }
        }
        frames?.wait(until: condition) { [weak self] settled in
            guard let self else {
                return
            }
            self.state.update(keyState: self.window.isKeyWindow ? .key : .notKey)
            self.window.displayIfNeeded()
            var values = self.facts()
            values["settled"] = settled ? "yes" : "no"
            report(values)
        }
    }

    /// Breaks one probe's subject for its broken run (DESIGN.md 4.2: each probe also runs once with a deliberate
    /// breakage that must fail), while the facts go on describing the shell as built, so the measure that reads the
    /// capture against them must fail.
    private func apply(_ breakage: ShellBreakage) {
        broken.insert(breakage)
        switch breakage {
        case .seam:
            intendedPane = wash.paneRectInField
            wash.frame = CGRect(x: wash.frame.minX + 6, y: wash.frame.minY, width: wash.frame.width - 6, height: wash.frame.height)
        case .cardCorner:
            card.placement = CardPlacement(layout: .edgeToEdge)
        case .lights:
            // The rail starts 40 pt under the window's top edge; the tile moves 30 pt above the rail's top, so it
            // spans 10 to 46 pt from the top, across the traffic lights' row at 20 pt.
            if let tile = rail.subviews.first {
                tile.frame.origin.y = rail.frame.height - tile.frame.height + 30
            }
        case .corners:
            let replacement = CornerProbeGlass(frame: cornerProbe.frame, radii: [4, 4, 4, 4])
            cornerProbe.removeFromSuperview()
            cornerBackdrop.addSubview(replacement)
            cornerProbe = replacement
        case .platters:
            break
        case .rowSize:
            // A size other than the one the system's sidebar icon size gives, so the pinned table cannot follow it.
            rowTable.rowSizeStyle = Self.systemRowSize == .medium ? .large : .medium
        case .grouping:
            header.spacing = 40
        case .placeholder:
            let band = field.painter.colour(at: CGPoint(x: window.frame.width / 2, y: 20)).color
            toolbar.searchField.placeholderAttributedString = NSAttributedString(string: "Search example.org", attributes: [.foregroundColor: band])
        case .bandNarrow:
            toolbar.band.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true
        case .bandPlatter:
            toolbar.band.wantsLayer = true
            toolbar.band.layer?.backgroundColor = NSColor(white: 1, alpha: 0.3).cgColor
        case .bandBlocker:
            let sink = MouseSink(frame: toolbar.band.bounds)
            sink.autoresizingMask = [.width, .height]
            toolbar.band.addSubview(sink, positioned: .below, relativeTo: nil)
        case .sendTint:
            // A white bezel only makes the system draw the glyph dark, which still reads; with no glyph at all
            // nothing on the platter reaches 3:1.
            send.image = NSImage(size: CGSize(width: 15, height: 15))
        }
    }

    /// `window`'s frame in screen points from the main display's top left corner, as the driver posts gestures.
    static func screenFrame(of window: NSWindow) -> ScreenFrame {
        let top = NSScreen.screens.first?.frame.maxY ?? window.frame.maxY
        return ScreenFrame(x: window.frame.minX, y: top - window.frame.maxY, width: window.frame.width, height: window.frame.height)
    }

    /// The AppKit frame of `frame`, given in screen points from the main display's top left corner.
    static func appKitFrame(fromScreen frame: ScreenFrame) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: frame.x, y: top - frame.y - frame.height, width: frame.width, height: frame.height)
    }

    /// Whether the system reports what `expectation` names.
    func holds(_ expectation: SettleExpectation) -> Bool {
        switch expectation {
        case .reduceTransparency(let on): NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency == on
        case .increaseContrast(let on): NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast == on
        case .glassTint(let amount): abs(UserDefaults.standard.double(forKey: "NSGlassTintAmount") - amount) < 0.001
        case .sidebarSize(let mode): UserDefaults.standard.integer(forKey: "NSTableViewDefaultSizeMode") == mode
        }
    }

    /// The window number, the elements' frames (window points from the top leading corner) and the colours the
    /// field and wash should show at the seam points, which the check compares with the capture.
    func facts() -> [String: String] {
        let workspace = NSWorkspace.shared
        var values: [String: String] = [
            "windowNumber": String(window.windowNumber), "width": String(Double(window.frame.width)), "height": String(Double(window.frame.height)),
            "appearance": window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])?.rawValue ?? "",
            "key": window.isKeyWindow ? "key" : "notKey", "fullScreen": window.styleMask.contains(.fullScreen) ? "yes" : "no",
            "floatingAllowed": ShellLayout.floatingAllowed ? "yes" : "no",
            "reduceTransparency": workspace.accessibilityDisplayShouldReduceTransparency ? "on" : "off",
            "increaseContrast": workspace.accessibilityDisplayShouldIncreaseContrast ? "on" : "off",
            "overrideReduceTransparency": overrides.reduceTransparency ? "on" : "off",
            "overrideIncreaseContrast": overrides.increaseContrast ? "on" : "off",
            "systemRowSize": Self.name(of: Self.systemRowSize),
            "glassTint": String(UserDefaults.standard.double(forKey: "NSGlassTintAmount")),
            "rowSize": Self.name(of: rowTable.effectiveRowSizeStyle),
            "toolbarItems": (window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []).joined(separator: ","),
        ]
        values["card"] = frameText(card)
        values["pane"] = frameText(wash)
        values["accountTile"] = rail.subviews.first.map(frameText)
        values["send"] = frameText(send)
        values["composer"] = frameText(composer)
        // The `platters` breakage moves the frames the render emulation would draw the platters at by 6 pt.
        let platterShift: CGFloat = broken.contains(.platters) ? 6 : 0
        values["composerGlass"] = (composer.contentView?.subviews.first).map { frameText($0, shiftedBy: platterShift) }
        values["header.facepile"] = (header.contentView?.subviews.first).map { frameText($0, shiftedBy: platterShift) }
        values["header.actions"] = (header.contentView?.subviews.last).map { frameText($0, shiftedBy: platterShift) }
        values["pills.first"] = (pills.contentView?.subviews.first).map { frameText($0, shiftedBy: platterShift) }
        values["pills.second"] = (pills.contentView?.subviews.last).map { frameText($0, shiftedBy: platterShift) }
        values["rows"] = rows.map(frameText).joined(separator: ";")
        let band = toolbar.band
        values["searchField"] = frameText(band.searchField)
        values["band"] = frameText(band)
        values["band.help"] = frameText(band.help)
        values["band.back"] = frameText(band.back)
        values["band.forward"] = frameText(band.forward)
        let leading = ToolbarBandView.searchLeading(contentLeading: band.contentLeading)
        values["bandRules"] = [ToolbarBandView.helpTrailing, ToolbarBandView.forwardBeforeSearch, ToolbarBandView.arrowPitch].map { String(Double($0)) }
            .joined(separator: ",")
        values["searchExpected"] = "\(Double(leading)),\(Double(ToolbarBandView.searchWidth(leading: leading, windowWidth: window.frame.width)))"
        values["screenFrame"] = Self.screenFrame(of: window).text
        values["screenAsked"] = ShellPlacement.asked ?? ""
        values["builtinBeside"] = ShellPlacement.builtinBeside() == nil ? "no" : "yes"
        values["windowScreen"] = window.screen.map { ShellPlacement.isBuiltin($0) ? "builtin" : "external" } ?? "none"
        values["zoomed"] = window.isZoomed ? "yes" : "no"
        values["miniaturized"] = window.isMiniaturized ? "yes" : "no"
        values["doubleClickAction"] = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        values["titlebarHeight"] = String(Double(window.frame.height - window.contentLayoutRect.height))
        values["corner"] = frameText(cornerProbe)
        values["cornerBackdrop"] = String(Self.backdropColour.hex, radix: 16)
        values["cornerRadii"] = CornerProbeGlass.radii.map { String(Double($0)) }.joined(separator: ",")
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            values["trafficLight.\(index)"] = window.standardWindowButton(kind).map(frameText)
        }
        let painter = field.painter
        var seams: [String] = []
        let pane = intendedPane ?? wash.paneRectInField
        if !wash.isHidden {
            // Across the pane's leading edge, where the rail's field meets the wash: the trailing gutter carries the
            // card's own shadow (2.6.6), which is the card's separation, not a seam.
            for y in stride(from: pane.minY + 20, to: pane.maxY - 20, by: 80) {
                let rail = CGPoint(x: pane.minX - 4, y: y)
                seams.append(sample(rail, painter.colour(at: rail)))
                let inside = CGPoint(x: pane.minX + 4, y: y)
                seams.append(sample(inside, painter.paneColour(at: inside, paneTop: pane.minY, paneHeight: pane.height)))
            }
        }
        for x in stride(from: CGFloat(80), to: window.frame.width - 40, by: 120) where !window.styleMask.contains(.fullScreen) {
            let band = CGPoint(x: x, y: 20)
            seams.append(sample(band, painter.colour(at: band)))
        }
        values["seams"] = seams.joined(separator: ";")
        for (key, y) in [("bandRow", CGFloat(20)), ("bandRowTop", 9)] {
            values[key] = stride(from: CGFloat(60), to: window.frame.width, by: 1).map { x in String(painter.colour(at: CGPoint(x: x, y: y)).hex, radix: 16) }
                .joined(separator: ";")
        }
        values["cardColour"] = String(FabricColor.resolved(.cardBackground, in: card.designAppearance).hex, radix: 16)
        return values
    }

    /// One seam sample: "x,y,rrggbb".
    private func sample(_ point: CGPoint, _ colour: SRGBValue) -> String {
        "\(Double(point.x)),\(Double(point.y)),\(String(colour.hex, radix: 16))"
    }

    /// Sets the window's appearance from `dark` and the Increase Contrast override (the high-contrast appearances, as
    /// the design harness renders them) and returns its name.
    private func applyAppearance() -> NSAppearance.Name {
        let name: NSAppearance.Name =
            switch (dark, overrides.increaseContrast) {
            case (false, false): .aqua
            case (true, false): .darkAqua
            case (false, true): .accessibilityHighContrastAqua
            case (true, true): .accessibilityHighContrastDarkAqua
            }
        window.appearance = NSAppearance(named: name)
        return name
    }

    /// The row size the system's sidebar icon size gives a source list (`NSTableViewDefaultSizeMode`: 1 small, 2 medium,
    /// 3 large; medium when unset), read and never written.
    static var systemRowSize: NSTableView.RowSizeStyle {
        switch UserDefaults.standard.integer(forKey: "NSTableViewDefaultSizeMode") {
        case 1: .small
        case 3: .large
        default: .medium
        }
    }

    /// A row size style's name.
    private static func name(of style: NSTableView.RowSizeStyle) -> String {
        switch style {
        case .small: "small"
        case .medium: "medium"
        case .large: "large"
        case .custom: "custom"
        case .default: "default"
        @unknown default: "unknown"
        }
    }

    /// A view's frame in window points from the top leading corner, "x,y,w,h".
    private func frameText(_ view: NSView) -> String {
        frameText(view, shiftedBy: 0)
    }

    /// A view's frame in window points from the top leading corner, "x,y,w,h", moved `shift` points along x.
    private func frameText(_ view: NSView, shiftedBy shift: CGFloat) -> String {
        let rect = view.convert(view.bounds, to: nil).offsetBy(dx: shift, dy: 0)
        let height = window.contentView?.bounds.height ?? window.frame.height
        return [rect.minX, height - rect.maxY, rect.width, rect.height].map { String(Double($0)) }.joined(separator: ",")
    }
}

/// R2's glass: an `NSGlassEffectView` subclass whose corners come only from its `cornerConfiguration` override, four
/// different fixed radii, so a capture shows whether the glass follows the configuration.
@MainActor
final class CornerProbeGlass: NSGlassEffectView {
    /// The radii the shell reports as configured: top left, top right, bottom left, bottom right.
    static let radii: [CGFloat] = [20, 4, 4, 12]
    /// The radii this glass is configured with: `radii`, or other ones for R2's broken run.
    private let configured: [CGFloat]

    /// A glass in `frame` whose four corners take `radii` (top left, top right, bottom left, bottom right).
    init(frame: CGRect, radii: [CGFloat]) {
        configured = radii.count == 4 ? radii : Self.radii
        super.init(frame: frame)
    }

    /// The probe is never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// The four fixed corners of `configured`.
    @available(macOS 27.0, *)
    override var cornerConfiguration: NSViewCornerConfiguration? {
        .corners(
            topLeftRadius: .fixed(configured[0]), topRightRadius: .fixed(configured[1]), bottomLeftRadius: .fixed(configured[2]),
            bottomRightRadius: .fixed(configured[3]))
    }
}

/// The deliberate breakages of the probes' broken runs (DESIGN.md 4.2), each named by what it breaks and read by the
/// measure of the probe or `GlassScreenCheck` item beside it.
enum ShellBreakage: String {
    /// The list wash starts 6 pt after the pane's edge, so field shows where the wash should be (item 2: R3, R6).
    case seam
    /// The card takes the edge-to-edge placement's square corners (item 3: R1).
    case cardCorner
    /// The account tile moves up across the traffic lights' row (item 8: R5).
    case lights
    /// R2's glass is configured with four 4 pt corners while the facts report 20, 4, 4 and 12 (R2).
    case corners
    /// The source-list table pins its row size, so it no longer follows the system's sidebar icon size (R15).
    case rowSize
    /// The frames the render emulation reports for the platters move 6 pt (R17).
    case platters
    /// The header's container merges its two capsules (`spacing` 40; item 5: R10).
    case grouping
    /// The search field's placeholder takes the band's own colour (item 1: R7).
    case placeholder
    /// Send loses its glyph, so nothing on its tinted platter stands out (item 9: R11).
    case sendTint
    /// The band item is held to 500 pt, so it no longer fills the toolbar (B1).
    case bandNarrow
    /// A white fill sits behind the band's controls, as a platter would (B2).
    case bandPlatter
    /// A view over the band's empty part keeps the mouse to itself, so the title bar never sees a drag or a double click
    /// there (B3, B4).
    case bandBlocker
}

/// The `bandBlocker` breakage's view: it takes every mouse down and never lets the window move.
final class MouseSink: NSView {
    /// Takes the press.
    override func mouseDown(with event: NSEvent) {}

    /// Never a handle for the window.
    override var mouseDownCanMoveWindow: Bool {
        false
    }
}

/// One command of the glass channel.
enum ShellCommand {
    /// Light or dark.
    case appearance(dark: Bool)
    /// The list pane shown or hidden (the sidebar toggled).
    case sidebar(shown: Bool)
    /// Into or out of full screen.
    case fullScreen(on: Bool)
    /// The helper panel takes key.
    case notKey
    /// The window takes key back.
    case key
    /// Wait until the system reports every expectation.
    case settle([SettleExpectation])
    /// The app's own accessibility forms for the shell alone.
    case override(ShellOverrides)
    /// A new window width.
    case resize(width: CGFloat)
    /// Wait until the window's screen frame differs from this one, or the window is miniaturized.
    case awaitFrame(ScreenFrame)
    /// Put the window back to this screen frame, out of the Dock and unzoomed.
    case restoreFrame(ScreenFrame)
    /// One probe's deliberate breakage.
    case breakage(ShellBreakage)
    /// Quit.
    case quit
    /// A command this shell does not know; reported with the facts as they are.
    case unknown

    /// The command named `name` with `argument`.
    init(_ name: String, argument: String?) {
        switch name {
        case "appearance": self = .appearance(dark: argument == "dark")
        case "sidebar": self = .sidebar(shown: argument != "hidden")
        case "fullScreen": self = .fullScreen(on: argument == "on")
        case "notKey": self = .notKey
        case "key": self = .key
        case "settle": self = .settle((argument ?? "").split(separator: ",").compactMap { SettleExpectation(String($0)) })
        case "override": self = .override(ShellOverrides(argument ?? ""))
        case "resize": self = Double(argument ?? "").map { .resize(width: CGFloat($0)) } ?? .unknown
        case "awaitFrame": self = ScreenFrame(argument ?? "").map(ShellCommand.awaitFrame) ?? .unknown
        case "restoreFrame": self = ScreenFrame(argument ?? "").map(ShellCommand.restoreFrame) ?? .unknown
        case "break": self = ShellBreakage(rawValue: argument ?? "").map(ShellCommand.breakage) ?? .unknown
        case "quit": self = .quit
        default: self = .unknown
        }
    }
}

/// A window's frame in screen points from the main display's top left corner, written "x,y,w,h".
struct ScreenFrame: Equatable {
    /// The leading edge.
    let x: CGFloat
    /// The top edge.
    let y: CGFloat
    /// The width.
    let width: CGFloat
    /// The height.
    let height: CGFloat

    /// A frame from its parts.
    init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The frame written "x,y,w,h"; nothing for other text.
    init?(_ text: String) {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else {
            return nil
        }
        self.init(x: CGFloat(parts[0]), y: CGFloat(parts[1]), width: CGFloat(parts[2]), height: CGFloat(parts[3]))
    }

    /// "x,y,w,h".
    var text: String {
        [x, y, width, height].map { String(Double($0)) }.joined(separator: ",")
    }

    /// The largest difference of any part from `other`'s.
    func distance(to other: ScreenFrame) -> CGFloat {
        max(abs(x - other.x), abs(y - other.y), abs(width - other.width), abs(height - other.height))
    }
}

/// The accessibility forms the shell applies to itself (the `override` command), as the design harness renders them:
/// Reduce Transparency through the shell's display options, Increase Contrast through those and the high-contrast
/// appearance. The system's own settings stay as they are.
struct ShellOverrides: Equatable {
    /// Fabric's drawing as under Reduce Transparency.
    var reduceTransparency = false
    /// The shell as under Increase Contrast.
    var increaseContrast = false

    /// No override.
    init() {}

    /// The overrides written `reduceTransparency=on,increaseContrast=on`; `none` or other text is no override.
    init(_ text: String) {
        for part in text.split(separator: ",") {
            switch part {
            case "reduceTransparency=on": reduceTransparency = true
            case "increaseContrast=on": increaseContrast = true
            default: break
            }
        }
    }

    /// `options` with the overrides on top.
    func applied(to options: DisplayOptions) -> DisplayOptions {
        var options = options
        if reduceTransparency {
            options.transparency = .reduced
        }
        if increaseContrast {
            options.contrast = .increased
        }
        return options
    }
}

/// What `settle` waits for the system to report.
enum SettleExpectation {
    /// Reduce Transparency on or off.
    case reduceTransparency(Bool)
    /// Increase Contrast on or off.
    case increaseContrast(Bool)
    /// The Liquid Glass tint slider at this amount.
    case glassTint(Double)
    /// The system's sidebar icon size as its global default holds it (`NSTableViewDefaultSizeMode`: 1 small, 2 medium,
    /// 3 large). R15 then reads what the table makes of it, so the shell never waits for the answer it is asked about.
    case sidebarSize(Int)

    /// The expectation written `key=value`.
    init?(_ text: String) {
        let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            return nil
        }
        switch parts[0] {
        case "reduceTransparency": self = .reduceTransparency(parts[1] == "on")
        case "increaseContrast": self = .increaseContrast(parts[1] == "on")
        case "glassTint":
            guard let amount = Double(parts[1]) else {
                return nil
            }
            self = .glassTint(amount)
        case "sidebarSize":
            let modes = ["small": 1, "medium": 2, "large": 3]
            guard let mode = modes[parts[1]] else {
                return nil
            }
            self = .sidebarSize(mode)
        default:
            return nil
        }
    }
}

/// Runs each waiting step once its condition holds and two display-link frames have ticked after that: the frames
/// are the signal that what changed has been drawn (DESIGN.md 4.2), and every frame checks the conditions again, so a
/// condition that holds is seen at the next frame, never after a wait on time. A condition still false after
/// `frameBudget` frames ends its step as not settled, which the check reports as a failure: a setting the system
/// never applies must fail the check, not hold the machine's quiet queue.
@MainActor
final class FrameWaiter: NSObject {
    /// One waiting step.
    private struct Step {
        /// What must hold.
        let condition: () -> Bool
        /// What runs after, told whether the condition held.
        let then: (Bool) -> Void
        /// Frames left before the step ends unsettled.
        var budget: Int
        /// Frames still to tick once the condition held; nil while it does not hold yet.
        var framesLeft: Int?
    }

    /// The steps, oldest first.
    private var steps: [Step] = []
    /// The display link, running while a step waits.
    private var link: CADisplayLink?
    /// The view whose display the link follows.
    private weak var view: NSView?

    /// A waiter following `view`'s display.
    init(view: NSView) {
        self.view = view
        super.init()
    }

    /// The frames a condition may take to hold.
    static let frameBudget = 1200

    /// Runs `then(true)` once `condition` holds and two frames have ticked after it, or `then(false)` when it has not
    /// held within `frameBudget` frames.
    func wait(until condition: @escaping () -> Bool, then: @escaping (Bool) -> Void) {
        steps.append(Step(condition: condition, then: then, budget: Self.frameBudget, framesLeft: nil))
        guard link == nil, let view else {
            return
        }
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// One frame: advances every step and stops the link when none is left.
    @objc private func tick(_ link: CADisplayLink) {
        var finished: [() -> Void] = []
        steps = steps.compactMap { step in
            var step = step
            if let left = step.framesLeft {
                if left <= 1 {
                    finished.append { step.then(true) }
                    return nil
                }
                step.framesLeft = left - 1
            } else if step.condition() {
                step.framesLeft = 2
            } else if step.budget <= 0 {
                finished.append { step.then(false) }
                return nil
            } else {
                step.budget -= 1
            }
            return step
        }
        if steps.isEmpty {
            self.link?.invalidate()
            self.link = nil
        }
        finished.forEach { $0() }
    }
}
