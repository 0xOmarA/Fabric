package import AppKit
internal import FabricComponents
internal import FabricStrings

/// What one switch of the Server Administration sheet shows.
nonisolated package enum ServerAdministrationSwitch: Sendable, Equatable {
    /// The server does not grant this action: no row.
    case absent
    /// The state is being read: the row shows, disabled.
    case reading
    /// The server's answer.
    case shown(isOn: Bool)
}

/// One connection of the person's sessions, as the sheet words it.
nonisolated package struct ServerAdministrationConnection: Sendable, Equatable {
    /// The IP address, the row's title.
    package let address: String
    /// The reading of this connection's last activity, when known.
    package let lastSeen: String?
    /// The reported client identification, when supplied.
    package let agent: String?

    /// Keeps optional metadata in its original role even when one value is missing.
    package init(address: String, lastSeen: String?, agent: String?) {
        self.address = address
        self.lastSeen = lastSeen
        self.agent = agent
    }
}

/// One device of the person's sessions.
nonisolated package struct ServerAdministrationDevice: Sendable, Equatable {
    /// The caption: the device ID, or "Not linked to a device".
    package let caption: String
    /// Its connections.
    package let connections: [ServerAdministrationConnection]

    /// A device of its parts.
    package init(caption: String, connections: [ServerAdministrationConnection]) {
        self.caption = caption
        self.connections = connections
    }
}

/// What the Server Administration sheet shows for one person (DESIGN 3.13.16).
nonisolated package struct ServerAdministrationContent: Sendable, Equatable {
    /// The person's name.
    package var person: String
    /// The account's server, named in the footer.
    package var server: String
    /// Suspend Account.
    package var suspend: ServerAdministrationSwitch
    /// Lock Account.
    package var lock: ServerAdministrationSwitch
    /// The person's sessions; nil while they are read or when the server refuses the lookup.
    package var devices: [ServerAdministrationDevice]?
    /// Why the last change or read failed.
    package var problem: String?

    /// A grant and the permitted status reads are in progress.
    package var checkingAccess = false
    /// The separately read sessions are still being fetched.
    package var readingSessions = false
    /// The latest answer for each of these controls is still being read.
    package var readingActions: Set<ServerAdministrationAction> = []
    /// The current problem came from a read that can be repeated.
    package var retryRead = false
    /// The server rejected further commands for this subject.
    package var commandsRefused = false
    /// The signed-in account no longer has permission to inspect this subject.
    package var accessRevoked = false
    /// The account whose own grant controls this view.
    package var revocableAccount: String?
    /// The active account has no network path.
    package var offline = false
    /// Confirmed writes still waiting for the server, one per offered action.
    package var pendingActions: Set<ServerAdministrationAction> = []

    /// The latest confirmed value of the requested control.
    package func state(for action: ServerAdministrationAction) -> ServerAdministrationSwitch {
        action == .suspend ? suspend : lock
    }

    /// Updates the settled control without replacing the other action's value.
    package mutating func setState(_ state: ServerAdministrationSwitch, for action: ServerAdministrationAction) {
        switch action {
        case .suspend: suspend = state
        case .lock: lock = state
        }
    }

    /// Content of its parts.
    package init(
        person: String, server: String, suspend: ServerAdministrationSwitch, lock: ServerAdministrationSwitch, devices: [ServerAdministrationDevice]?,
        problem: String?
    ) {
        self.person = person
        self.server = server
        self.suspend = suspend
        self.lock = lock
        self.devices = devices
        self.problem = problem
    }
}

/// Which switch of the sheet was turned.
nonisolated package enum ServerAdministrationAction: Sendable, Hashable {
    /// Suspend Account.
    case suspend
    /// Lock Account.
    case lock
}

/// The Server Administration sheet (DESIGN 3.13.16, `admin.md`): stacked over the details, titled with the page's
/// title, it holds Suspend Account and Lock Account as Slack's switch rows (each only where the server grants it,
/// disabled until the server's answer arrived, and refusing a click that only brings Fabric forward, as every switch of
/// a Settings card does), then the person's sessions, one card per device with a row per connection, and the footer
/// "Only administrators of example.org can see this.". A switch's turn is handed to `onSwitch` with the state asked
/// for; the switch shows the server's answer again on the next `content`, so it moves only when the server answered.
package final class ServerAdministrationSheet: FormSheetController {
    /// What the sheet shows.
    package var content: ServerAdministrationContent {
        didSet {
            if content != oldValue {
                build()
            }
        }
    }
    /// A switch was turned, asking for the state given.
    package var onSwitch: (@MainActor (ServerAdministrationAction, Bool) -> Void)?

    /// Reads the capability and state again for the same person.
    package var onRetry: (() -> Void)?

    /// The parent's content height measured before the sheet attaches.
    private let initialParentHeight: CGFloat
    /// The sheet width chosen by the presenting window.
    private let sheetWidth: CGFloat
    /// Keeps the sessions at the same position when the moderation controls refresh.
    private let sessions = AppKitFormViewport(spacing: AppKitFormLayout.listEntryGap)
    /// The device content already mounted in the viewport.
    private var mountedDevices: [ServerAdministrationDevice] = []
    /// Whether the viewport also holds the person, the switches and their lines, because the sheet would otherwise
    /// leave the sessions too little room or pass the parent's limit (a narrow or short parent).
    package private(set) var scrollsWholeBody = false
    /// Identifies the newest complete request for this particular sheet.
    package private(set) var readGeneration: UInt64 = 0

    /// Begins a new request, so late answers from its predecessor cannot take over.
    package func beginRead() -> UInt64 {
        readGeneration &+= 1
        return readGeneration
    }

    /// A sheet showing `content`, fitted to the measured parent.
    package init(
        content: ServerAdministrationContent, parentHeight: CGFloat = AppKitFormViewport.defaultParentHeight,
        parentWidth: CGFloat = ServerAdministrationLayout.preferredWidth
    ) {
        self.content = content
        initialParentHeight = parentHeight
        sheetWidth = ServerAdministrationLayout.width(in: parentWidth)
        super.init()
    }

    /// Refits the device viewport when the containing window resizes.
    override package func viewDidLayout() {
        if let sheet, sessions.isDescendant(of: sheet) { sessions.fit(in: sheet, parentHeight: parentHeight) }
        super.viewDidLayout()
    }

    /// Uses the current host height once the sheet attaches.
    private var parentHeight: CGFloat {
        hostWindow?.sheetParent?.contentLayoutRect.height ?? initialParentHeight
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the sheet.
    override package func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    /// The switches' card, the sessions and the footer.
    private func build() {
        guard isViewLoaded else {
            return
        }
        var rows: [SettingsRow] = []
        for action in [ServerAdministrationAction.suspend, .lock] {
            let state = content.state(for: action)
            guard state != .absent else { continue }
            let pending = content.pendingActions.contains(action)
            let unavailable = content.checkingAccess || content.retryRead || content.commandsRefused || pending
                || content.offline || content.readingActions.contains(action)
            rows.append(.status(switchRow(action, state: state, unavailable: unavailable)))
            if pending {
                let words = action == .suspend ? L10n.serverAdminUpdatingSuspension() : L10n.serverAdminUpdatingLock()
                rows.append(.status(progress(label: words)))
            }
        }
        var body: [NSView] = [FormKit.label(content.person, font: FormKit.bodyFont, ink: .metaText)]
        if !rows.isEmpty {
            let card = SettingsCardView.make(rows: rows, target: self, readOnly: false)
            card.setAccessibilityLabel(L10n.serverAdminTitle())
            body.append(card)
        }
        if content.checkingAccess, !content.offline {
            body.append(FormKit.label(FormsCopy.adminReading(L10n.serverAdminTitle()), font: FormKit.metaFont, ink: .metaText))
        }
        if let problem = content.problem, !content.offline {
            if content.retryRead {
                body.append(FormWeatherLine(problem, buttonTitle: FormsCopy.tryAgain, target: self, action: #selector(retryPressed)))
            } else {
                body.append(FormKit.label(problem, font: FormKit.metaFont, ink: .metaText, lines: 0))
            }
        }
        let devices = content.devices ?? []
        if !devices.isEmpty || (content.readingSessions && !content.offline) {
            body.append(FormKit.label(L10n.serverAdminSessions(), font: FabricFont.font(size: 13, weight: .semibold, design: .standard), ink: .metaText))
            if !devices.isEmpty { body.append(sessions) }
            if content.readingSessions, !content.offline { body.append(progress(label: FormsCopy.adminReading(L10n.serverAdminSessions()))) }
        }
        if content.offline {
            body.append(FormKit.label(L10n.serverAdminOffline(), font: FormKit.metaFont, ink: .metaText, lines: 2))
        }
        if !content.accessRevoked {
            body.append(FormKit.label(L10n.serverAdminFooter(server: content.server), font: FabricFont.font(size: 12.5, weight: .regular, design: .standard), ink: .metaText, lines: 2))
        }
        let done = FormKit.dialogButton(L10n.serverAdminDone(), style: .green)
        done.target = self
        done.action = #selector(donePressed)
        done.keyEquivalent = "\r"
        let sheet = FormSheetView(width: sheetWidth, title: L10n.serverAdminTitle(), body: body, buttons: [done])
        if !devices.isEmpty {
            sessions.fit(in: sheet, parentHeight: parentHeight)
        }
        if mountedDevices != devices || scrollsWholeBody {
            mountedDevices = devices
            scrollsWholeBody = false
            sessions.show(devices.flatMap(Self.deviceViews), parentHeight: parentHeight)
        } else if !devices.isEmpty {
            sessions.fit(inParent: parentHeight)
        }
        if let split = crowdedSplit(of: body, in: sheet) {
            show(wholeBodySheet(above: Array(body[..<split.above]), below: Array(body[split.below...]), devices: devices, done: done))
            return
        }
        show(sheet)
    }

    /// Where the body divides when it cannot show as laid out: what scrolls (before `above`) and the lines kept under
    /// the viewport (from `below`); nil when the sessions keep their least room and the sheet keeps the parent's limit.
    private func crowdedSplit(of body: [NSView], in sheet: FormSheetView) -> (above: Int, below: Int)? {
        if let place = body.firstIndex(where: { $0 === sessions }) {
            let least = min(AdministrationMetrics.leastSessionsHeight, sessions.naturalHeight)
            return sessions.visibleHeight < least ? (place, place + 1) : nil
        }
        guard body.count > 1, sheet.fittingSize.height > AppKitFormViewport.formHeight(inParent: parentHeight) else {
            return nil
        }
        return (body.count - 1, body.count - 1)
    }

    /// The sheet whose viewport holds everything above the sessions with them, the lines below them kept in view under
    /// it, so a narrow or short parent still shows the sessions and reaches every row by scrolling.
    private func wholeBodySheet(above: [NSView], below: [NSView], devices: [ServerAdministrationDevice], done: FormButton) -> FormSheetView {
        let sheet = FormSheetView(width: sheetWidth, title: L10n.serverAdminTitle(), body: [sessions] + below, buttons: [done])
        scrollsWholeBody = true
        sessions.show(above + devices.flatMap(Self.deviceViews), parentHeight: parentHeight)
        sessions.fit(in: sheet, parentHeight: parentHeight)
        return sheet
    }

    /// Shares the standard subtitle row and leaves the switch slot unavailable until its value is confirmed.
    private func switchRow(_ action: ServerAdministrationAction, state: ServerAdministrationSwitch, unavailable: Bool) -> FormSwitchRow {
        let (title, help, command) = switch action {
        case .suspend: (L10n.serverAdminSuspend(), L10n.serverAdminSuspendLine(), #selector(suspendTurned(_:)))
        case .lock: (L10n.serverAdminLock(), L10n.serverAdminLockLine(), #selector(lockTurned(_:)))
        }
        let value: Bool? = if case .shown(let isOn) = state { isOn } else { nil }
        let row = FormSwitchRow(symbol: nil, title: title, line: help, isOn: value)
        row.toggle.target = self
        row.toggle.action = command
        row.toggle.isEnabled = value != nil && !unavailable
        return row
    }

    /// Marks the affected region while its own response is still pending.
    private func progress(label: String) -> NSView {
        AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: FormKit.label(label, font: FormKit.metaFont, ink: .metaText))
    }

    /// Keeps a device's caption next to its existing connection card.
    private static func deviceViews(_ device: ServerAdministrationDevice) -> [NSView] {
        let rows: [SettingsRow] = device.connections.map { connection in
            .status(AppKitFormMetadataView(
                title: connection.address, date: connection.lastSeen, detail: connection.agent,
                titleFont: DetailsType.label, detailFont: DetailsType.meta,
                ink: FabricColor.color(.bodyText), detailInk: FabricColor.color(.metaText)))
        }
        let card = SettingsCardView.make(rows: rows, target: nil, readOnly: false)
        card.setAccessibilityLabel(device.caption)
        let caption = FormKit.label(device.caption, font: FabricFont.font(size: 12.5, weight: .regular, design: .monospaced), ink: .metaText)
        return [caption, card]
    }

    /// Suspend Account was turned.
    @objc private func suspendTurned(_ sender: FormToggle) {
        request(.suspend, from: sender)
    }

    /// Lock Account was turned.
    @objc private func lockTurned(_ sender: FormToggle) {
        request(.lock, from: sender)
    }

    /// Leaves the confirmed value in the native control while asking or writing.
    private func request(_ action: ServerAdministrationAction, from sender: FormToggle) {
        guard case .shown(let current) = content.state(for: action) else { return }
        let requested = sender.state == .on
        sender.state = current ? .on : .off
        onSwitch?(action, requested)
    }

    /// Retries the read for this sheet.
    @objc private func retryPressed() {
        onRetry?()
    }

    /// Done closes the sheet.
    @objc private func donePressed() {
        cancel()
    }
}
