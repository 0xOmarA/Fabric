import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// Delivery health as PN's scenarios observe it (PN 1.10): the notices in the shared center.
extension CenterRecords {
    /// The health notices added so far (identifier prefix `fab1.h.`), with the problem code their tag carries, oldest
    /// first.
    func healthNotices() throws -> [HealthNoticeAdd] {
        try adds().compactMap { add in
            guard case .healthNotice(let tag) = add.request.marker else {
                return nil
            }
            return HealthNoticeAdd(add: add, problem: tag.problem.rawValue)
        }
    }
}

/// One health notice add.
struct HealthNoticeAdd: Sendable {
    /// The add.
    let add: CenterAdd
    /// The problem code of its tag.
    let problem: String
}
