package import AppKit
package import FabricCore
package import FabricPlatform
package import FabricPresentation
package import Foundation

/// How a log export ended.
nonisolated package enum LogExportOutcome: Sendable, Equatable {
    /// The file was written.
    case written(LogExportSummary)
    /// It was not.
    case failed(LogExportError)
}

/// Writes the log file: `PlatformLogExporter` is the production conformance over the unified log.
nonisolated package protocol LogExporting: Sendable {
    /// Writes the last 24 hours of Fabric's entries, secrets removed, to `destination`.
    func export(to destination: URL) async -> LogExportOutcome
}

/// The production exporter: PN 1.14's `OSLogExporter`, which scans every line for secrets before it is written.
///
/// The agent's own entries are merged by the app role's menu command after it asked the agent to write its file
/// (`logExportRequested`); this exporter writes what the unified log offers this process and, for an administrator,
/// every process.
nonisolated package struct PlatformLogExporter: LogExporting {
    /// An exporter of Fabric's own subsystem.
    package init() {}

    /// Writes the entries to `destination`.
    package func export(to destination: URL) async -> LogExportOutcome {
        do throws(LogExportError) {
            return .written(try await OSLogExporter().exportRecent(to: destination))
        } catch {
            return .failed(error)
        }
    }
}

/// How the export ended, including that it took too long.
nonisolated package enum LogExportResult: Sendable, Equatable {
    /// The file was written.
    case written(LogExportSummary)
    /// It was not.
    case failed(LogExportError)
    /// No answer in time; the file may still be completed.
    case timedOut
}

/// Where Export Logs stands.
nonisolated package enum LogExportState: Sendable, Equatable {
    /// Nothing runs.
    case idle
    /// The file is being written; `share` is how much of the period is read (nil until the read reports, or where the
    /// export cannot tell: the merged export of a user who is not an administrator).
    case exporting(URL, share: Double? = nil)
    /// It ended; the user dismisses the result.
    case finished(URL, LogExportResult)
}

/// The model behind "Export Logs…" in Settings → Advanced and the File menu (ES 1.8.11, PN 1.14): the user picks a file,
/// the log is written to it, and the export ends in a typed result, never in a spinner.
///
/// ```swift
/// model.begin(chooser: PanelFileChooser(), on: window)
/// ```
package final class LogExportModel: StateModel<LogExportState> {
    /// How long an export may take before the form says so.
    package static let limit = Duration.seconds(300)
    /// How often the form reads how far the export has got.
    package static let readingStep = Duration.milliseconds(250)
    /// The suggested name of the file.
    package static let suggestedName = "fabric-logs.txt"

    /// Writes the file.
    private let exporter: any LogExporting
    /// One destination picker at a time, even before any write has started.
    private var choosingDestination = false
    /// Bounds the export.
    private let runner: AttemptRunner<LogExportOutcome>
    /// Follows the running export's reach; cancelled when it ends, so `settled()` never waits for it.
    private let following = ModelTasks()
    /// The clock the reach is read on.
    private let clock: OpenedClock
    /// The activity the reading counts in, as the deadline's does, so a test's clock waits for it.
    private let activity: Activity
    /// Where the outcome is announced.
    private let poster: any AccessibilityPosting
    /// Whether VoiceOver runs, read before the announcement.
    private let screenReader: any ScreenReaderStatus

    /// Completes a confirmed successful write while the presenting action is still current.
    private let written: (LogExportModel, URL) -> Void

    /// A model exporting through `exporter`, announcing its outcome through `poster` while `screenReader` says VoiceOver
    /// runs.
    package init(
        exporter: any LogExporting, time: TimeSource, poster: any AccessibilityPosting = SystemAccessibilityPoster(),
        screenReader: any ScreenReaderStatus = SystemScreenReaderStatus(),
        written: @escaping (LogExportModel, URL) -> Void = { _, _ in }
    ) {
        self.exporter = exporter
        self.poster = poster
        self.screenReader = screenReader
        self.written = written
        runner = AttemptRunner(time: time)
        clock = .continuous(of: time)
        activity = time.activity
        super.init(.idle)
        settles(on: runner)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        runner.discarded
    }

    /// Asks for the file with a save panel that is a sheet on `window`, the window the form is in, and starts the
    /// export once it is chosen; a cancelled panel changes nothing.
    package func begin(chooser: any FileChoosing, on window: NSWindow?) {
        guard runner.isSettled, !choosingDestination else { return }
        if case .exporting = state { return }
        choosingDestination = true
        chooser.chooseExportDestination(suggestedName: Self.suggestedName, on: window) { [weak self] destination in
            guard let self else { return }
            choosingDestination = false
            if let destination { export(to: destination) }
        }
    }

    /// Writes the log to `destination`, unless an export already runs.
    private func export(to destination: URL) {
        if case .exporting = state {
            return
        }
        move(to: .exporting(destination))
        let exporter = exporter
        let reach = LogExportReach()
        follow(reach, writing: destination)
        runner.start(limit: Self.limit, operation: {
            await LogExportReach.$current.withValue(reach) { await exporter.export(to: destination) }
        }) { [weak self] end in
            switch end {
            case .finished(.written(let summary)): self?.finish(destination, .written(summary))
            case .finished(.failed(let error)): self?.finish(destination, .failed(error))
            case .timedOut: self?.finish(destination, .timedOut)
            }
        }
    }

    /// Shows how the export to `destination` ended and tells VoiceOver once, at medium priority (DESIGN.md 3.32.6: a
    /// sheet's progress turning into an outcome): Export Logs… gave way to the progress line and then to the result, so
    /// the control VoiceOver was on is gone, and without the announcement a VoiceOver user would never hear whether the
    /// file was written.
    private func finish(_ destination: URL, _ result: LogExportResult) {
        following.cancelAll()
        move(to: .finished(destination, result))
        if screenReader.state == .running {
            poster.announce(LogExportCopy.result(result, file: destination.lastPathComponent), priority: .medium, from: NSApplication.shared)
        }
        if case .written = result {
            written(self, destination)
        }
    }

    /// Reads `reach` every `readingStep` while the export to `destination` runs, so the form's bar moves as the log is
    /// read (V1N-14).
    private func follow(_ reach: LogExportReach, writing destination: URL) {
        following.cancelAll()
        let clock = clock
        following.spawn(tracked: activity, "logExport.reach") { [weak self] in
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: Self.readingStep)
                } catch {
                    return
                }
                guard let self, case .exporting(destination, let shown) = state else {
                    return
                }
                let share = reach.share
                if share != shown {
                    move(to: .exporting(destination, share: share))
                }
            }
        }
    }

    /// The user saw the result.
    package func dismiss() {
        guard case .finished = state else {
            return
        }
        move(to: .idle)
    }
}
