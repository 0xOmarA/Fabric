package import AppKit
package import FabricCore
package import FabricMedia
internal import FabricPresentation

/// What the animated pictures of one window play by (DESIGN C42, ES 1.5.4): its clock, autoplay choice and exposure.
/// The same player can run in an offscreen composition test with a manual clock and simulated window exposure.
///
/// ```swift
/// let tileAnimations = TileAnimationContext(time: time, options: options, surroundings: .system)
/// row.mediaBox.tileAnimations = tileAnimations
/// ```
@MainActor
package final class TileAnimationContext {
    /// Where a cell's window exposure is read.
    package enum Surroundings: Equatable {
        /// The window's actual AppKit visibility.
        case system
        /// Fixed window exposure, for offscreen tests. The view's own clipping still applies.
        case fixed(window: CellVisibility)
    }

    /// The clocks frames are timed on and the activity their task is counted in.
    package let time: TimeSource
    /// The display options.
    private let options: DisplayOptionsSource
    /// Where window exposure is read; a change tells every player.
    package var surroundings: Surroundings {
        didSet {
            changed()
        }
    }
    /// The players told of each change, by registration.
    private var players: [UInt64: () -> Void] = [:]
    /// The number of the last registration.
    private var lastPlayer: UInt64 = 0
    /// The registration with the options.
    private var optionsRegistration: DisplayOptionsRegistration?
    /// The observation of the windows and application entering or leaving view.
    private var observation: NotificationObservation?

    /// A context over `time`, `options` and `surroundings`.
    package init(time: TimeSource, options: DisplayOptionsSource, surroundings: Surroundings) {
        self.time = time
        self.options = options
        self.surroundings = surroundings
        optionsRegistration = options.observe { [weak self] _ in
            self?.changed()
        }
        observation = NotificationObservation(
            center: .default,
            names: [
                NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            ],
            object: nil, delivery: .mainQueue
        ) { [weak self] in
            guard self?.surroundings == .system else {
                return
            }
            self?.changed()
        }
    }

    /// The conditions of a cell in `window` that is `visibility` now.
    package func conditions(visibility: CellVisibility, window: NSWindow?) -> AnimationConditions {
        let exposed: Bool
        switch surroundings {
        case .system:
            exposed = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } == true
                && NSApp?.isHidden != true
        case .fixed(let window):
            exposed = window == .visible
        }
        let visible = exposed && visibility == .visible && !covered
        return AnimationConditions(autoplay: options.options.autoplay, visibility: visible ? .visible : .hidden)
    }

    /// The in-window viewer covers the transcript and thread.
    package var covered = false {
        didSet {
            if covered != oldValue {
                changed()
            }
        }
    }

    /// Calls `player` at every change of settings or window exposure, until cancelled.
    func register(_ player: @escaping () -> Void) -> () -> Void {
        lastPlayer &+= 1
        let number = lastPlayer
        players[number] = player
        return { [weak self] in
            self?.players[number] = nil
        }
    }

    /// Tells every player.
    private func changed() {
        for player in players.values {
            player()
        }
    }

    /// Ends the registration when the timeline goes away.
    isolated deinit {
        optionsRegistration?.cancel()
    }
}

/// The frames of an animated picture in one tile. Autoplay loops while visible and resumes from its held frame.
/// Manual playback loops until toggled off or the tile goes out of view, then returns to the first frame.
///
/// Frames are timed on the context's continuous clock in a task counted in its activity, so a test on a manual clock
/// advances one frame by moving the clock by that frame's delay.
///
/// ```swift
/// let player = TileAnimationPlayer(animation, context: tileAnimations, conditions: { [weak self] in self?.conditions() }) { frame in
///     layer.contents = frame
/// }
/// ```
@MainActor
package final class TileAnimationPlayer {
    /// The animation.
    package let animation: AnimatedImage
    /// The context.
    private let context: TileAnimationContext
    /// The cell's conditions now; nil when the cell went.
    private let conditions: () -> AnimationConditions?
    /// Where each frame goes.
    private let show: (CGImage) -> Void
    /// Told when `decision` changes, so the tile shows or hides the play circle.
    private let decided: (AnimationDecision) -> Void
    /// The index of the frame shown.
    package private(set) var frame = 0
    /// What the player does now.
    package private(set) var decision = AnimationDecision.hold
    /// Whether the person started playback while autoplay was off.
    package private(set) var playingManually = false
    /// The task advancing frames while the decision is play.
    private var task: Task<Void, Never>?
    /// Ends the registration with the context.
    private var unregister: (() -> Void)?

    /// A player of `animation` showing its frames through `show`, deciding by `conditions`; `decided` hears each decision.
    package init(
        _ animation: AnimatedImage, context: TileAnimationContext, conditions: @escaping () -> AnimationConditions?,
        show: @escaping (CGImage) -> Void, decided: @escaping (AnimationDecision) -> Void
    ) {
        self.animation = animation
        self.context = context
        self.conditions = conditions
        self.show = show
        self.decided = decided
        unregister = context.register { [weak self] in
            self?.refresh()
        }
    }

    /// Starts or stops manual playback. Returns whether the visible tile handled the action.
    package func togglePlayback() -> Bool {
        guard let now = conditions(), now.autoplay == .off, now.visibility == .visible else {
            return false
        }
        playingManually.toggle()
        refresh()
        return true
    }

    /// Decides again from the cell's conditions now, and starts, holds or stills the frames.
    package func refresh() {
        guard let now = conditions() else {
            stop()
            return
        }
        if now.autoplay == .on || now.visibility == .hidden {
            playingManually = false
        }
        apply(playingManually ? .play : AnimationPolicy.decide(now))
    }

    /// Stops the frames for good: the tile shows something else, or went.
    package func stop() {
        task?.cancel()
        task = nil
        unregister?()
        unregister = nil
    }

    /// Moves to `next`.
    private func apply(_ next: AnimationDecision) {
        decision = next
        switch next {
        case .play:
            guard task == nil else {
                break
            }
            task = context.time.activity.root("ui.animation") { [weak self] in
                guard let self else {
                    return
                }
                await self.run()
            }
        case .hold:
            task?.cancel()
            task = nil
        case .still:
            task?.cancel()
            task = nil
            if frame != 0 {
                frame = 0
                show(animation.first.image)
            }
        }
        decided(next)
    }

    /// Advances frames until cancelled. Rechecks clipping before decoding and again before touching the layer.
    private func run() async {
        let clock = OpenedClock.continuous(of: context.time)
        while !Task.isCancelled {
            do throws(CancellationError) {
                try await clock.sleep(until: clock.now.advanced(by: delay(of: frame)))
            } catch {
                return
            }
            guard mayAdvance() else {
                return
            }
            let next = (frame + 1) % animation.frameCount
            let image = await animation.frame(at: next)
            guard mayAdvance() else {
                return
            }
            guard let image else {
                task = nil
                return
            }
            frame = next
            show(image)
        }
    }

    /// The view can be moved or its ancestors clipped between notifications.
    private func mayAdvance() -> Bool {
        guard !Task.isCancelled else {
            return false
        }
        guard conditions()?.visibility == .visible else {
            refresh()
            return false
        }
        return true
    }

    /// How long frame `index` shows.
    private func delay(of index: Int) -> Duration {
        animation.delays.indices.contains(index) ? animation.delays[index] : .milliseconds(100)
    }

    /// Ends the task and the registration when the player goes.
    isolated deinit {
        task?.cancel()
        unregister?()
    }
}
