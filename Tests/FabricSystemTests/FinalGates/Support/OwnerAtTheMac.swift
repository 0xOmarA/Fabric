import Foundation
import Testing

/// Whether the owner is at the Mac for a report leg that takes the focus: ES-B11 `app.idleCPU` brings the bench bundle to
/// the front, floats a window over it and sends it to the Dock (`AppGuiReportTests/appIdleCPUReport`). The owner says so
/// by hand with `FABRIC_OWNER_AT_THE_MAC=1` on the final checks' run; a job of the machine queue (`TESTQ_JOB` set) is never
/// attended, whatever else its environment holds, so no unattended run takes the owner's focus.
///
/// ```swift
/// @Test(.enabled(if: OwnerAtTheMac.isPresent, OwnerAtTheMac.reason)) func appIdleCPUReport() async throws { ... }
/// ```
enum OwnerAtTheMac {
    /// The variable the owner sets by hand.
    static let variable = "FABRIC_OWNER_AT_THE_MAC"
    /// Why a leg that takes the focus did not run.
    static let reason: Comment = "takes the focus: runs only with the owner at the Mac (FABRIC_OWNER_AT_THE_MAC=1, never a queue job)"

    /// Whether this process's environment says the owner is at the Mac.
    static var isPresent: Bool {
        isPresent(in: ProcessInfo.processInfo.environment)
    }

    /// Whether `environment` says the owner is at the Mac: the owner's variable set to 1, outside every queue job.
    static func isPresent(in environment: [String: String]) -> Bool {
        environment[variable] == "1" && environment["TESTQ_JOB"] == nil
    }
}
