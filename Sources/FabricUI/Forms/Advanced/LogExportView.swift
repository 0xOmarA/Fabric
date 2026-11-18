internal import FabricPlatform
internal import FabricPresentation
internal import FabricStrings
internal import Foundation
internal import SwiftUI

/// The sentences of Settings → Advanced → Export Logs.
nonisolated package enum LogExportCopy {
    /// The export button.
    package static let button = "Export Logs…"
    /// The Export Logs sheet's name, which VoiceOver announces when it opens.
    package static let title = "Export Logs"
    /// Explanation of what is exported: the period, and what the file can and cannot hold.
    package static var explanation: String { L10n.settingsLogExportExplanation() }
    /// Progress text.
    package static let exporting = "Writing the log…"
    /// The dismiss button.
    package static let done = "Done"

    /// What the export ended with.
    package static func result(_ result: LogExportResult, file: String) -> String {
        switch result {
        case .written(let summary): "Wrote \(summary.entries) log lines to \(file)."
        case .failed(.storeUnavailable): "macOS did not let Fabric read its log."
        case .failed(.readFailed): "The log could not be read."
        case .failed(.destinationUnwritable): "The file could not be written. Choose another place."
        case .failed(.inputUnreadable): "A part of the log could not be read."
        case .timedOut: "That is taking longer than expected. The file may still be completed."
        }
    }
}

/// Settings › Advanced › Logs (3.24.12) in the Preferences rows: Export Logs… with its help line, then its progress
/// and its result as a status line.
///
/// ```swift
/// LogExportRows(model: export, chooser: PanelFileChooser())
/// ```
struct LogExportRows: View {
    /// The model whose state is shown.
    let model: LogExportModel
    /// Picks the file.
    let chooser: any FileChoosing
    /// The window the rows are in, which the save panel is a sheet on.
    @State private var host = HostWindow()

    /// The rows.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.state {
            case .idle:
                PrefsButtonRow([PrefsButton(LogExportCopy.button) { model.begin(chooser: chooser, on: host.window) }])
            case .exporting:
                PrefsStatusLine(LogExportCopy.exporting).padding(.bottom, 10)
            case .finished(let url, let result):
                PrefsStatusLine(LogExportCopy.result(result, file: url.lastPathComponent), button: PrefsButton(LogExportCopy.done) { model.dismiss() })
                    .padding(.bottom, 10)
            }
            PrefsText(LogExportCopy.explanation, role: .prefsHelp, colour: .fixed(.metaText))
        }
        .background(HostWindowReader(host: host))
    }
}
