internal import AppKit
internal import FabricCore
internal import FabricUI
internal import os

/// The probe shell of DESIGN.md 4.2 (W14.16): a real window, shown on screen, built from W14.16's own field, list
/// wash, cards, toolbar and glass pieces with 5.2's fictional content and no account or network, so
/// `GlassShellChecks` can capture it through `FabricTestDriver` and run `GlassScreenCheck`'s nine items.
///
/// It records `glassShellShown` once the window is visible (its `occlusionState` holds `.visible`, a signal, never a
/// wait on time) with the window number and the frames and expected colours the check compares the capture with, and
/// `glassShellChanged` after each command of `ProbeChannel.glass(of:)`: `appearance` (`light`, `dark`), `sidebar`
/// (toggle), `fullScreen` (toggle), `notKey` and `key` (a helper panel takes and gives back key), `quit`.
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
            shell.perform(userInfo["command"] ?? "", argument: userInfo["argument"]) { values in
                recorder.record(.glassShellChanged, token: userInfo["token"], values: values)
            }
        }
        shell.onFirstVisible = { values in
            recorder.record(.glassShellShown, values: values)
        }
        shell.show()
        application.activate()
        await ProbeRunLoop.run(application, performing: ProbeJobs(), keepingAlive: [shell, commands])
    }
}

/// The shell's window and its pieces.
@MainActor
final class GlassShell: NSObject, NSToolbarDelegate {
    /// The window, 1440 x 900, with the transparent compact toolbar of 2.9.10.
    let window: NSWindow
    /// The display options the shell's own drawing follows: the system's.
    let options = DisplayOptionsSource.system()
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
    /// The helper panel that takes key for the inactive item.
    let helper = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 120, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
    /// Called once with the shown record's values.
    var onFirstVisible: (([String: String]) -> Void)?
    /// The occlusion observation.
    private var occlusion: (any NSObjectProtocol)?

    /// The toolbar's search item.
    private let search = NSSearchToolbarItem(itemIdentifier: .init("search"))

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
        let toolbar = NSToolbar(identifier: "glass-shell")
        toolbar.delegate = self
        toolbar.centeredItemIdentifiers = [.init("search")]
        window.toolbar = toolbar
        window.contentView = field
        build()
    }

    /// Lays the shell out: the rail on the field, the list pane, the card with its header capsules, rows, pills and
    /// composer.
    private func build() {
        field.addSubview(rail)
        rail.frame = CGRect(x: 0, y: 40, width: 72, height: 860)
        for (index, y) in [CGFloat(10), 62, 122, 182].enumerated() {
            let tile = NSView(frame: CGRect(x: 18, y: y, width: 36, height: 36))
            tile.wantsLayer = true
            tile.layer?.cornerRadius = FabricMetric[.railTileRadius]
            tile.layer?.backgroundColor = FabricColor.color(index == 0 ? .accountTile : .railTileSelected).cgColor
            tile.identifier = .init(index == 0 ? "account-tile" : "rail-tile-\(index)")
            rail.addSubview(tile)
        }
        field.addSubview(wash)
        field.addSubview(card)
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

    /// Orders the window in and records it once it is visible.
    func show() {
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window.occlusionState.contains(.visible), let report = self.onFirstVisible else {
                    return
                }
                self.onFirstVisible = nil
                report(self.facts())
            }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// Performs one command and reports the facts after it.
    func perform(_ command: String, argument: String?, report: @escaping ([String: String]) -> Void) {
        switch command {
        case "appearance": window.appearance = NSAppearance(named: argument == "dark" ? .darkAqua : .aqua)
        case "sidebar": wash.isHidden.toggle()
        case "fullScreen": window.toggleFullScreen(nil)
        case "notKey": helper.makeKeyAndOrderFront(nil)
        case "key": helper.orderOut(nil); window.makeKeyAndOrderFront(nil)
        case "quit": NSApplication.shared.terminate(nil)
        default: break
        }
        state.update(keyState: window.isKeyWindow ? .key : .notKey)
        window.displayIfNeeded()
        report(facts())
    }

    /// The window number, the elements' frames (window points from the top leading corner) and the colours the
    /// field and wash should show at the seam points, which the check compares with the capture.
    func facts() -> [String: String] {
        var values: [String: String] = [
            "windowNumber": String(window.windowNumber), "width": String(Double(window.frame.width)), "height": String(Double(window.frame.height)),
            "appearance": window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])?.rawValue ?? "",
            "key": window.isKeyWindow ? "key" : "notKey", "fullScreen": window.styleMask.contains(.fullScreen) ? "yes" : "no",
            "floatingAllowed": ShellLayout.floatingAllowed ? "yes" : "no",
        ]
        values["card"] = frameText(card)
        values["pane"] = frameText(wash)
        values["accountTile"] = rail.subviews.first.map(frameText)
        values["send"] = frameText(send)
        values["composer"] = frameText(composer)
        values["header.facepile"] = (header.contentView?.subviews.first).map(frameText)
        values["header.actions"] = (header.contentView?.subviews.last).map(frameText)
        values["pills.first"] = (pills.contentView?.subviews.first).map(frameText)
        values["pills.second"] = (pills.contentView?.subviews.last).map(frameText)
        values["rows"] = rows.map(frameText).joined(separator: ";")
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            values["trafficLight.\(index)"] = window.standardWindowButton(kind).map(frameText)
        }
        let painter = field.painter
        var seams: [String] = []
        let pane = wash.paneRectInField
        for y in stride(from: pane.minY + 20, to: pane.maxY - 20, by: 80) {
            let gutter = CGPoint(x: pane.maxX + 4, y: y)
            seams.append("\(Double(gutter.x)),\(Double(gutter.y)),\(String(painter.colour(at: gutter).hex, radix: 16))")
            let inside = CGPoint(x: pane.maxX - 4, y: y)
            seams.append("\(Double(inside.x)),\(Double(inside.y)),\(String(painter.paneColour(at: inside, paneTop: pane.minY, paneHeight: pane.height).hex, radix: 16))")
        }
        for x in stride(from: CGFloat(80), to: 1400, by: 120) {
            let band = CGPoint(x: x, y: 20)
            seams.append("\(Double(band.x)),\(Double(band.y)),\(String(painter.colour(at: band).hex, radix: 16))")
        }
        values["seams"] = seams.joined(separator: ";")
        values["cardColour"] = String(FabricColor.resolved(.cardBackground, in: card.designAppearance).hex, radix: 16)
        return values
    }

    /// A view's frame in window points from the top leading corner, "x,y,w,h".
    private func frameText(_ view: NSView) -> String {
        let rect = view.convert(view.bounds, to: nil)
        let height = window.contentView?.bounds.height ?? window.frame.height
        return [rect.minX, height - rect.maxY, rect.width, rect.height].map { String(Double($0)) }.joined(separator: ",")
    }

    /// The toolbar's items: Show Sidebar, Back and Forward, the centred search field.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .init("backForward"), .flexibleSpace, .init("search"), .flexibleSpace]
    }

    /// The same items.
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    /// Builds the Back and Forward group and the search field.
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier.rawValue {
        case "search":
            search.preferredWidthForSearchField = FabricMetric.searchFieldWidth(windowWidth: window.frame.width)
            search.searchField.placeholderString = "Search example.org"
            return search
        case "backForward":
            let back = NSToolbarItem(itemIdentifier: .init("back"))
            back.image = FabricSymbol.image(SymbolUse(.chevronLeft, 13.5, .semibold))
            back.label = "Back"
            let forward = NSToolbarItem(itemIdentifier: .init("forward"))
            forward.image = FabricSymbol.image(SymbolUse(.chevronRight, 13.5, .semibold))
            forward.label = "Forward"
            let group = NSToolbarItemGroup(itemIdentifier: itemIdentifier)
            group.subitems = [back, forward]
            return group
        default:
            return nil
        }
    }
}
