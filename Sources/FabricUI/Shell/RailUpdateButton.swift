internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPlatform
internal import FabricPresentation
internal import FabricStrings

/// A one-time install uses the same verified offer and handoff as Software Updates.
final class RailUpdateButton: KeyStopButton, PointerHoverable {
    private let hover = PointerHover(activity: .activeAlways)
    private let tasks = ModelTasks()
    private var watch: ModelTask?
    private var updates: UpdateCoordinator?
    private var offer: UpdateOffer.Identity?
    private var pending: UpdateOffer.Identity?
    private var progress: Double?
    private var failed = false
    private var hovered = false
    var contrast = ContrastSetting.standard { didSet { needsDisplay = true } }
    var needsSettings: () -> Void = {}
    var visibilityChanged: () -> Void = {}
    var suppressed = false { didSet { updateVisibility() } }
    private var hasUpdate = false
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        isHidden = true
        isBordered = false
        title = ""
        identifier = NSUserInterfaceItemIdentifier("railUpdate")
        target = self
        action = #selector(install)
        activatesFocusedReturn = true
        hover.install(on: self)
    }

    required init?(coder: NSCoder) { nil }

    func follow(_ coordinator: UpdateCoordinator?) {
        watch?.cancel()
        updates = coordinator
        pending = nil
        show(nil)
        guard let coordinator, coordinator.supportsInstallation else { return }
        watch = tasks.spawnCancellable { [weak self] in
            var snapshot = await coordinator.snapshot()
            var previous: UpdateSnapshot?
            while !Task.isCancelled, self?.updates === coordinator {
                if previous != snapshot {
                    self?.show(snapshot)
                    previous = snapshot
                }
                guard let next = await coordinator.nextRailSnapshot(after: snapshot.status) else { return }
                snapshot = next
            }
        }
    }

    private func updateVisibility() {
        let hidden = suppressed || !hasUpdate
        guard isHidden != hidden else { return }
        isHidden = hidden
        if hidden { hovered = false }
        visibilityChanged()
    }

    private func show(_ snapshot: UpdateSnapshot?) {
        guard let snapshot, snapshot.canInstall, !snapshot.managed, snapshot.canCheck,
              let available = snapshot.offer, !snapshot.deferred else {
            hasUpdate = false
            offer = nil
            updateVisibility()
            return
        }
        let label: String
        var fraction: Double?
        var actionable = false
        var staged = false
        var problem = false
        let version = available.version.description
        switch snapshot.status {
        case .available, .checking:
            label = L10n.updatesAvailable(version: version)
            actionable = true
        case .downloading(_, let bytes):
            let total = available.identity.size
            fraction = min(1, max(0, Double(bytes) / Double(max(1, total))))
            label = L10n.updatesDownloading(version: version, downloaded: LocalPaneCopy.size(bytes), total: LocalPaneCopy.size(total))
        case .verifying:
            fraction = 1
            label = L10n.updatesVerifying()
        case .ready, .waiting(_, .activeSession):
            staged = true
            label = L10n.updatesReady(version: version)
            actionable = true
        case .waiting(_, .network):
            label = L10n.updatesWaitingNetwork()
            actionable = true
        case .waiting(_, .call): label = L10n.updatesWaitingCall()
        case .waiting(_, .finishingWork): label = L10n.updatesFinishingWork()
        case .waiting(_, .otherCopy): label = L10n.updatesOtherCopy()
        case .waiting(_, .power): label = L10n.updatesWaitingPower()
        case .waiting(_, .diskSpace): label = L10n.updatesWaitingDisk()
        case .installing:
            fraction = 1
            label = L10n.updatesInstalling(version: version)
        case .failed(.anotherCopy), .failed(.managed), .failed(.protectedLocation), .failed(.moveToApplications), .current, .firstCheck, .ahead:
            hasUpdate = false
            offer = nil
            updateVisibility()
            return
        case .failed:
            label = L10n.updatesFailed()
            problem = true
        }
        if case .waiting(_, let reason) = snapshot.status, reason != .network {
            staged = true
            actionable = true
        }
        let busy = !problem && (pending == available.identity || snapshot.installRequested)
        let message = busy && actionable && !staged ? L10n.updatesInstalling(version: version) : label
        let action = staged ? L10n.updatesRestartNow() : L10n.updatesDownloadAndInstall()
        let help = actionable && !busy ? action + " " + L10n.updatesRestartExplanation() : nil
        offer = available.identity
        failed = problem
        hasUpdate = true
        progress = fraction ?? (busy ? (staged ? 1 : 0) : nil)
        isEnabled = problem || (actionable && !busy)
        setVoiceOverLabel(message)
        setVoiceOverHelp(help)
        slackTooltip = SlackTooltip(message, subtitle: help)
        needsDisplay = true
        updateVisibility()
    }

    @objc private func install() {
        guard isEnabled, !isHidden, let updates, let offer else { return }
        if failed { needsSettings(); return }
        pending = offer
        isEnabled = false
        progress = 0
        needsDisplay = true
        tasks.spawn { [weak self] in
            do { try await updates.installOnce(offer) }
            catch { self?.needsSettings() }
            let snapshot = await updates.snapshot()
            guard let self, self.updates === updates else { return }
            self.pending = nil
            self.show(snapshot)
        }
    }

    func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let blue = FabricColor.color(.fixed(.railUpdate), contrast: contrast)
        let shade = isHighlighted ? 0.24 : hovered && isEnabled ? 0.12 : 0
        (blue.blended(withFraction: shade, of: .black) ?? blue).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)).fill()
        if let progress {
            let stroke = FabricMetric[.railUpdateRing]
            let track = NSBezierPath(ovalIn: bounds.insetBy(dx: stroke / 2, dy: stroke / 2))
            track.lineWidth = stroke
            FabricColor.color(.fixed(.railUpdateTrack), contrast: contrast).setStroke()
            track.stroke()
            if progress > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: centre, radius: bounds.midX - stroke / 2, startAngle: -90, endAngle: -90 + 360 * progress)
                arc.lineWidth = stroke
                arc.lineCapStyle = .round
                blue.setStroke()
                arc.stroke()
            }
        }
        let glyph = NSBezierPath()
        glyph.lineWidth = FabricMetric[.railUpdateArrow]
        glyph.lineCapStyle = .round
        glyph.lineJoinStyle = .round
        let x = centre.x, y = centre.y
        if failed {
            glyph.move(to: CGPoint(x: x, y: y - 7))
            glyph.line(to: CGPoint(x: x, y: y + 2))
            glyph.move(to: CGPoint(x: x, y: y + 7))
            glyph.line(to: CGPoint(x: x, y: y + 7.3))
        } else {
            glyph.move(to: CGPoint(x: x - 7, y: y - 1))
            glyph.line(to: CGPoint(x: x, y: y - 8))
            glyph.line(to: CGPoint(x: x + 7, y: y - 1))
            glyph.move(to: CGPoint(x: x, y: y - 8))
            glyph.line(to: CGPoint(x: x, y: y + 8))
        }
        FabricColor.color(.fixed(.onPrimary), contrast: contrast).setStroke()
        glyph.stroke()
    }
}
