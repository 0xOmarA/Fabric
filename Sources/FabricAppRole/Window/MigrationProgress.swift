package import AppKit
internal import FabricCore
internal import FabricPresentation
package import FabricStore
internal import os
internal import FabricUI

/// The deferred data migrations of the shown account as the window renders them (DC 2.6, ES C84): data transforms run
/// as resumable jobs after the first frame, one bounded chunk per fenced transaction, in whichever process owns the
/// account, so the UI never waits for them. This model reads the running jobs' progress rows (`migration_job`) through
/// the UI's reader after every commit and the window shows one non-blocking banner while any runs.
///
/// ```swift
/// let progress = MigrationProgressModel(readers: surface.readers, feed: surface.feed) { banner.show($0) }
/// ```
package final class MigrationProgressModel {
    /// The UI's reader pool.
    private let readers: ReaderPool
    /// Receives every change of the progress.
    private let changed: (MigrationProgress) -> Void
    /// The commit listener and its reads.
    private let tasks: ModelTasks
    /// The progress as last read.
    package private(set) var progress = MigrationProgress.none
    /// Reads made (tests and diagnostics).
    package private(set) var reads = 0

    /// A model reading `readers` after every commit `feed` reports, telling `changed` of each new progress.
    package init(readers: ReaderPool, feed: ChangeFeed, changed: @escaping (MigrationProgress) -> Void) {
        tasks = ModelTasks(census: feed.census)
        self.readers = readers
        self.changed = changed
        let subscription = feed.subscribeToEveryCommit()
        tasks.spawn { [weak self] in
            await self?.read()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.read()
            }
        }
    }

    /// Reads the running jobs and publishes their combined progress when it changed.
    private func read() async {
        let readers = readers
        let jobs: [MigrationJobProgress]
        do {
            jobs = try await readers.read { snapshot throws(StoreFailure) in try snapshot.runningMigrationJobs() }.value
        } catch {
            Log.ui.error("the migration progress could not be read: \(String(describing: error), privacy: .public)")
            return
        }
        reads += 1
        let next = MigrationProgress(jobs)
        guard next != progress else {
            return
        }
        progress = next
        changed(next)
    }
}

/// The combined progress of the running data migrations.
nonisolated package enum MigrationProgress: Sendable, Equatable {
    /// None runs.
    case none
    /// Some run; this many items of the estimate are done.
    case running(processed: Int64, total: Int64)

    /// The progress of `jobs`.
    package init(_ jobs: [MigrationJobProgress]) {
        guard !jobs.isEmpty else {
            self = .none
            return
        }
        self = .running(
            processed: jobs.reduce(0) { $0 + $1.fraction.processed }, total: jobs.reduce(0) { $0 + $1.fraction.total })
    }

    /// The share done, from 0 to 1.
    package var fraction: Double {
        switch self {
        case .none: 1
        case .running(let processed, let total): total > 0 ? min(1, Double(processed) / Double(total)) : 1
        }
    }
}

/// The banner of a running data migration: a sentence and a determinate progress bar, never blocking input.
package final class MigrationBannerView: NSView {
    /// The sentence.
    private let label = NSTextField(labelWithString: AppCopy.migrationRunning)
    /// The bar.
    private let bar = NSProgressIndicator()

    /// A banner showing no progress yet.
    package init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 32))
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.style = .bar
        label.textColor = FabricColor.color(.secondaryLabel)
        addSubview(label)
        addSubview(bar)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(AppCopy.migrationRunning)
    }

    /// Banners are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The fraction shown.
    package var fraction: Double {
        bar.doubleValue
    }

    /// Shows `progress`.
    package func show(_ progress: MigrationProgress) {
        bar.doubleValue = progress.fraction
        setAccessibilityValue(NSNumber(value: progress.fraction))
    }

    /// The banner's preferred height.
    package override var fittingSize: NSSize {
        NSSize(width: 400, height: 32)
    }

    /// Lays the sentence out left of the bar.
    package override func layout() {
        super.layout()
        let barWidth = min(240, bounds.width / 3)
        label.frame = NSRect(x: 12, y: (bounds.height - 18) / 2, width: max(bounds.width - barWidth - 36, 0), height: 18)
        bar.frame = NSRect(x: bounds.width - barWidth - 12, y: (bounds.height - 12) / 2, width: barWidth, height: 12)
    }
}
