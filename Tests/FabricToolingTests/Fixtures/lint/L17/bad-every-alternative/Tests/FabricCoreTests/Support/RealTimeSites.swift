import Darwin
import Foundation
import QuartzCore

/// One real-time site per alternative of every L17 pattern, one per line, so a pattern that loses an alternative
/// stops reporting its line.
struct RealTimeSites {
    /// A component that falls back to the continuous clock.
    init(clock: any Clock<Duration> = ContinuousClock()) {}
    /// A component that falls back to the suspending clock.
    init(sleeper: any Clock<Duration> = SuspendingClock()) {}
    /// A clock literal as the default: the continuous clock.
    func run(clock: some Clock<Duration> = .continuous) {}
    /// A clock literal as the default: the suspending clock.
    func pause(clock: some Clock<Duration> = .suspending) {}
    /// The system time source as the default.
    func start(time: TimeSource = .system) {}

    /// Every sleep, reading, construction and scheduling on the real clock.
    func sites(queue: DispatchQueue, group: DispatchGroup, loop: RunLoop, spec: timespec) async throws {
        try await Task.sleep(for: .seconds(1))
        Thread.sleep(forTimeInterval: 1)
        usleep(1_000)
        nanosleep([spec], nil)
        sleep(1)
        let continuous = ContinuousClock()
        let suspending = SuspendingClock()
        let started = ContinuousClock.now
        let woke = SuspendingClock.now
        let instant = ContinuousClock.Instant.now
        let named = TimeSource.system
        start(time: .system)
        let instants = SystemInstantClock()
        let dispatched = DispatchTime.now()
        let wall = DispatchWallTime.now()
        group.notify(deadline: .now())
        group.notify(wallDeadline: .now())
        let limit: DispatchTime = .now() + .seconds(1)
        let ticks = mach_absolute_time()
        let continuousTicks = mach_continuous_time()
        let approximateTicks = mach_approximate_time()
        let spec = clock_gettime(CLOCK_MONOTONIC, nil)
        let nanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let value = gettimeofday(nil, nil)
        let absolute = CFAbsoluteTimeGetCurrent()
        let media = CACurrentMediaTime()
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.asyncAfter(deadline: limit) {}
        let scheduled = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in }
        let published = Timer.publish(every: 1, on: .main, in: .common)
        let timer = Timer(timeInterval: 1, repeats: false) { _ in }
        let source = DispatchSource.makeTimerSource()
        RunLoop.current.run(until: limit)
        RunLoop.main.run()
        loop.run(until: Date.distantFuture)
        loop.run(mode: .default, before: Date.distantFuture)
        CFRunLoopRunInMode(.defaultMode, 1, false)
        _ = group.wait(timeout: limit)
        _ = group.wait(wallTimeout: .distantFuture)
        let now = Date()
        let alsoNow = Date.now
        let soon = Date(timeIntervalSinceNow: 5)
    }
}
