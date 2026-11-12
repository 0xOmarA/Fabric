package import FabricPlatform
package import FabricUI
package import Foundation

/// The shipping app's "Export Logs…" exporter (PN 1.14): every process of Fabric for an administrator, otherwise the
/// app's own entries merged with the agent's, which it asks for through `AppLogExport`. The sheet and Settings →
/// Advanced reach it through `InterfaceParts.exporter`.
///
/// ```swift
/// let exporter = AppLogExporter(AppLogExport(folder: LogExportFolder(paths: paths), source: OSLogExporter(), signals: signals, time: time))
/// ```
nonisolated package struct AppLogExporter: LogExporting {
    /// The exchange with the agent.
    package let exchange: AppLogExport

    /// An exporter over `exchange`.
    package init(_ exchange: AppLogExport) {
        self.exchange = exchange
    }

    /// Writes the entries to `destination`.
    package func export(to destination: URL) async -> LogExportOutcome {
        do throws(LogExportError) {
            return .written(try await exchange.export(to: destination))
        } catch {
            return .failed(error)
        }
    }
}
