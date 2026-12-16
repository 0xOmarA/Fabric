internal import AppKit
internal import AVKit
internal import FabricComponents
internal import FabricStrings

/// The transport sits below the video so an idle mouse cannot hide a focused control.
@MainActor
final class VideoPlaybackBar: ProgrammaticView {
    private let playback = KeyStopButton()
    private let position = PlaybackSlider(step: 5)
    private let volume = PlaybackSlider(step: 0.05)
    private let speaker = NSImageView()
    private let elapsed = NSTextField(labelWithString: "")
    private let player: AVPlayer
    private var observation: Any?
    var controls: [NSView] { [playback, position, volume] }

    init(_ player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        playback.isBordered = false
        playback.target = self
        playback.action = #selector(toggle)
        position.identifier = NSUserInterfaceItemIdentifier("fabric.video.playback-position")
        position.setVoiceOverLabel(L10n.mediaViewerPlaybackPosition())
        position.toolTip = L10n.mediaViewerPlaybackPosition()
        position.target = self
        position.action = #selector(seek)
        volume.minValue = 0
        volume.maxValue = 1
        volume.setVoiceOverLabel(L10n.mediaViewerVolume())
        volume.toolTip = L10n.mediaViewerVolume()
        volume.target = self
        volume.action = #selector(changeVolume)
        speaker.image = VideoTransportSymbol.volume
        speaker.hideFromVoiceOver()
        elapsed.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        elapsed.alignment = .center
        for control in [playback, position, elapsed, speaker, volume] { addSubview(control) }
        update()
        let refresh: @MainActor @Sendable () -> Void = { [weak self] in self?.update() }
        observation = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { _ in
            MainActor.assumeIsolated(refresh)
        }
    }

    isolated deinit {
        if let observation { player.removeTimeObserver(observation) }
    }

    override func layout() {
        super.layout()
        let volumeWidth = min(72, bounds.width * 0.14)
        let timeWidth = max(40, elapsed.intrinsicContentSize.width + 6)
        playback.frame = NSRect(x: 0, y: 0, width: MediaViewerMetrics.playbackButtonWidth, height: bounds.height)
        volume.frame = NSRect(x: bounds.width - volumeWidth, y: 0, width: volumeWidth, height: bounds.height)
        speaker.frame = NSRect(x: volume.frame.minX - 25, y: 0, width: MediaViewerMetrics.volumeGlyphWidth, height: bounds.height)
        elapsed.frame = NSRect(x: speaker.frame.minX - timeWidth - 4, y: (bounds.height - elapsed.intrinsicContentSize.height) / 2,
                               width: timeWidth, height: elapsed.intrinsicContentSize.height)
        let start = playback.frame.maxX + MediaViewerMetrics.scrubberGap
        position.frame = NSRect(x: start, y: 0, width: max(0, elapsed.frame.minX - 5 - start), height: bounds.height)
    }

    private func update() {
        let seconds = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        position.isEnabled = duration.isFinite && duration > 0
        position.maxValue = position.isEnabled ? duration : 1
        if seconds.isFinite && position.cell?.isHighlighted != true { position.doubleValue = seconds }
        if volume.cell?.isHighlighted != true { volume.doubleValue = player.isMuted ? 0 : Double(player.volume) }
        let text = Duration.seconds(seconds.isFinite ? max(0, seconds) : 0).formatted(.time(pattern: .minuteSecond))
        if elapsed.stringValue != text {
            elapsed.stringValue = text
            needsLayout = true
        }
        position.setAccessibilityValueDescription(text)
        let playing = player.rate != 0
        let title = playing ? L10n.mediaViewerPause() : L10n.mediaViewerPlay()
        if playback.toolTip != title {
            playback.toolTip = title
            playback.setVoiceOverLabel(title)
            playback.image = VideoTransportSymbol.playback(playing: playing)
        }
    }

    @objc private func toggle() {
        if player.rate == 0 { player.play() } else { player.pause() }
        update()
    }

    @objc private func seek() {
        player.seek(to: CMTime(seconds: position.doubleValue, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    @objc private func changeVolume() {
        player.isMuted = false
        player.volume = Float(volume.doubleValue)
    }
}

/// Gives keyboard and accessibility adjustments the same time or volume step.
private final class PlaybackSlider: NSSlider {
    private let step: Double
    private let outline = FormFocusOutlineView(radius: MediaViewerMetrics.sliderCornerRadius) { FabricColor.resolved(.focusRing, in: DesignAppearance($0)).color }

    init(step: Double) {
        self.step = step
        super.init(frame: .zero)
        focusRingType = .none
        addSubview(outline)
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

    override func layout() {
        super.layout()
        outline.frame = bounds.insetBy(dx: 0, dy: 2)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { outline.isHidden = false }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { outline.isHidden = true }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123, 125: _ = accessibilityPerformDecrement()
        case 124, 126: _ = accessibilityPerformIncrement()
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(step) }
    override func accessibilityPerformDecrement() -> Bool { adjust(-step) }

    private func adjust(_ change: Double) -> Bool {
        guard isEnabled else { return false }
        doubleValue = max(minValue, min(maxValue, doubleValue + change))
        return sendAction(action, to: target)
    }
}
