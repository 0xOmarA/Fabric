import Foundation
import Testing

/// Which code performs the probe roles' platform calls (the suite's copy of the probe's `ProbeBackend`; the probe is
/// an executable, so the names are mirrored instead of imported).
///
/// PN-P1 to PN-P6 run once per backend: through the direct calls of the wave-0 checks (PLAN W0.7), and through
/// FabricPlatform's production adapters, W10.1's acceptance, which must reproduce what the direct calls recorded.
/// `ScratchBundle.assemble` writes the raw value to `<results>/probe-backend` before any role starts, and every launch
/// record names the backend that role runs.
enum ProbeBackend: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `UNUserNotificationCenter`, `SMAppService`, `NSRunningApplication`, `NSWorkspace` and
    /// `DistributedNotificationCenter` called directly.
    case platformCalls = "platform-calls"
    /// `UserNotificationPresenter`, `ServiceManagementRegistration`, `RunningProcessProbe`, `ApplicationLauncher` and
    /// `DistributedProcessSignals`.
    case productionAdapters = "production-adapters"

    /// The file in the results folder that names the backend.
    static let fileName = "probe-backend"

    /// The raw value, as the test report names each case.
    var testDescription: String { rawValue }

    /// The fact file name of `check` under this backend: the check's own name for the direct calls, so the wave-0
    /// facts keep their names, and the name with the backend appended for the adapters.
    func factName(_ check: String) -> String {
        switch self {
        case .platformCalls: check
        case .productionAdapters: "\(check).\(rawValue)"
        }
    }
}
