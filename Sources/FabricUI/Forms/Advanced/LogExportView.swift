internal import FabricPlatform
internal import Foundation
internal import SwiftUI

/// The sentences of Settings → Advanced → Export Logs.
nonisolated package enum LogExportCopy {
    /// The export button.
    package static let button = "Export Logs…"
    /// Explanation of what is exported.
    package static let explanation = "Writes Fabric's log of the last 24 hours to a file you choose, with passwords, keys and tokens removed, so you can send it with a bug report."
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

/// Settings → Advanced → Export Logs: the button, its progress and its result.
///
/// ```swift
/// LogExportView(model: export, chooser: PanelFileChooser())
/// ```
struct LogExportView: View {
    /// The model whose state is shown.
    let model: LogExportModel
    /// Picks the file.
    let chooser: any FileChoosing

    /// The pane.
    var body: some View {
        Form {
            Section {
                Text(LogExportCopy.explanation)
                    .fixedSize(horizontal: false, vertical: true)
                switch model.state {
                case .idle:
                    TextButton(title: LogExportCopy.button) { model.begin(chooser: chooser) }
                case .exporting:
                    BusyRow(text: LogExportCopy.exporting, cancelLabel: nil) {}
                case .finished(let url, let result):
                    if case .written = result {
                        SuccessRow(text: LogExportCopy.result(result, file: url.lastPathComponent))
                    } else {
                        NoticeRow(text: LogExportCopy.result(result, file: url.lastPathComponent))
                    }
                    TextButton(title: LogExportCopy.done) { model.dismiss() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
