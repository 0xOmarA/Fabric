package import AppKit
package import FabricCore
package import FabricMedia
internal import FabricPresentation

/// What the animated pictures of one window play by (DESIGN C42, ES 1.5.4): its clocks, the display options with Reduce
/// Motion and Auto-play animated images, and whether its window is key and the app active.
///
/// The app composes it over the system's clocks and settings; a test gives it a manual clock, fixed options and fixed
/// surroundings, so a frame advances when the test moves the clock and the key window is the test's word, not AppKit's.
///
/// ```swift
/// let tileAnimations = TileAnimationContext(time: .system, options: .shared, surroundings: .system)
/// row.mediaBox.tileAnimations = tileAnimations
/// ```
@MainActor
package final class TileAnimationContext {
    /// Where a cell's window focus and the app's activity are read.
    package enum Surroundings: Equatable {
        /// The window's `isKeyWindow` and `NSApp.isActive`, followed through their notifications.
        case system
        /// Fixed readings, for tests.
        case fixed(window: WindowFocus, app: AppActivity)
    }

    /// The clocks frames are timed on and the activity their task is counted in.
    package let time: TimeSource
    /// The display options.
    private let options: DisplayOptionsSource
    /// Where focus and activity are read; a change tells every player.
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
    /// The observation of key windows and the app's activity.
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
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSApplication.didBecomeActiveNotification,
                NSApplication.didResignActiveNotification,
            ],
            object: nil, delivery: .mainQueue
        ) { [weak self] in
            guard self?.surroundings == .system else {
                return
            }
            self?.changed()
        }
    }

    /// The context of the system's clocks, settings and windows.
    package static let system = TileAnimationContext(time: .system, options: .shared, surroundings: .system)

    /// The conditions of a cell in `window` that is `visibility` now.
    package func conditions(visibility: CellVisibility, window: NSWindow?) -> AnimationConditions {
        let shown = options.options
        let focus: WindowFocus
        let app: AppActivity
        switch surroundings {
        case .system:
            focus = window?.isKeyWindow == true ? .key : .notKey
            app = NSApp?.isActive == true ? .active : .inactive
        case .fixed(let window, let activity):
            focus = window
            app = activity
        }
        return AnimationConditions(
            autoplay: shown.autoplay, motion: shown.motion == .reduced ? .reduced : .full, visibility: visibility, window: focus, app: app)
    }

    /// Calls `player` at every change of the settings, the key window or the app's activity, until cancelled.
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
}

/// The frames of one animated picture in one tile (DESIGN C42): each frame shows for its delay while
/// `AnimationPolicy` says play; on hold it stays on the frame it shows and goes on from it; kept still by a setting it
/// shows the first frame and the tile shows the play circle, a press of which plays it once, through to its first frame.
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
    /// Whether the person asked for one playing that has not ended.
    package private(set) var playingOnce = false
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

    /// Plays the animation once from its first frame: the play circle, Return on the selected message or the Play action.
    package func playOnce() {
        guard decision == .still else {
            return
        }
        playingOnce = true
        refresh()
    }

    /// Decides again from the cell's conditions now, and starts, holds or stills the frames.
    package func refresh() {
        guard let now = conditions() else {
            stop()
            return
        }
        let next: AnimationDecision =
            switch AnimationPolicy.decide(now) {
            case .play: .play
            case .hold: .hold
            case .still: playingOnce ? AnimationPolicy.decideAsked(now) : .still
            }
        apply(next)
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
        let changed = next != decision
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
        if changed {
            decided(next)
        }
    }

    /// Advances frames, each after the delay of the one shown, until cancelled or a once-through playing reaches the first
    /// frame again.
    private func run() async {
        let clock = OpenedClock.continuous(of: context.time)
        var due = clock.now.advanced(by: delay(of: frame))
        while !Task.isCancelled {
            do throws(CancellationError) {
                try await clock.sleep(until: due)
            } catch {
                return
            }
            let next = (frame + 1) % animation.frameCount
            guard let image = await animation.frame(at: next), !Task.isCancelled else {
                return
            }
            frame = next
            show(image)
            due = due.advanced(by: delay(of: next))
            if playingOnce, next == 0 {
                playingOnce = false
                task = nil
                refresh()
                return
            }
        }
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
