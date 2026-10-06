package import FabricRuntime
package import Network
internal import FabricNet

/// What one `NWPathMonitor` update means for the runtime (PN 1.3.6, change record CR-W3-3): a satisfied path
/// carries its primary interface (`NWPath.availableInterfaces.first`), because the request coordinator starts a
/// network epoch when the primary interface changes (ES 1.3.7).
///
/// A satisfied path that lists no interface has no primary interface to name. It is not reported, rather than
/// reported with an invented name or as unsatisfied: either would start a wrong network epoch, while skipping it
/// keeps the previous status until the monitor's next update, and the update that follows names the interface.
///
/// ```swift
/// switch PathStatusReading(status: path.status, interfaces: path.availableInterfaces.map(\.name)) {
/// case .report(let status): emit(.path(status))
/// case .satisfiedWithoutInterface: break
/// }
/// ```
package enum PathStatusReading: Sendable, Equatable {
    /// The status to report.
    case report(PathStatus)
    /// Satisfied, but no interface is listed: nothing is reported.
    case satisfiedWithoutInterface

    /// The reading of a path with `status` whose available interfaces, in the system's order of preference, are
    /// named `interfaces`.
    package init(status: NWPath.Status, interfaces: [String]) {
        switch status {
        case .satisfied:
            guard let primary = interfaces.first else {
                self = .satisfiedWithoutInterface
                return
            }
            self = .report(.satisfied(PrimaryInterface(name: primary)))
        case .unsatisfied, .requiresConnection:
            self = .report(.unsatisfied)
        @unknown default:
            self = .report(.unsatisfied)
        }
    }
}
