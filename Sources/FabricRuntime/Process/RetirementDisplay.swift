package import FabricAccount
package import FabricCore

/// What one read of the registry's account set found. A read that failed is not an empty registry: the runtime
/// keeps what it shows and owns until a later read succeeds (C15: a transient error is never taken as a fact).
package enum AccountSetRead: Sendable, Equatable {
    /// The registry's accounts in display order.
    case read([RegisteredAccount])
    /// The registry could not be read now; it is read again after a backoff or at the next change
    /// (`AccountSetRetry`).
    case unreadable(RegistryFailure)
}

/// The registry retirements one process shows as `storeIntegrity(.retired(reason))` (C13, CR-W9-8), kept from one
/// read of the account set to the next.
///
/// Each successful read reports every account in stage `retired(reason)` and clears the report of an account it
/// showed that is no longer retired (its removal's logout began, or its row is gone). A failed read changes nothing:
/// clearing on it would take a transient registry error for "no retirement" and hide the problem until an unrelated
/// `accountsChanged` signal (C15).
///
/// ```swift
/// for report in display.reports(after: .read(rows)) {
///     await board.report(report.report, from: .custody, account: report.account)
/// }
/// ```
package struct RetirementDisplay: Sendable {
    /// The accounts whose retirement this process shows now.
    private var shown: Set<AccountKey> = []

    /// A display that shows nothing yet.
    package init() {}

    /// The accounts whose retirement is shown now.
    package var showing: Set<AccountKey> {
        shown
    }

    /// The reports `read` asks for, in registry order and then the clears; a failed read asks for none and keeps the
    /// shown set.
    package mutating func reports(after read: AccountSetRead) -> [RetirementReport] {
        guard case .read(let rows) = read else {
            return []
        }
        var retired: Set<AccountKey> = []
        var reports: [RetirementReport] = []
        for row in rows {
            if case .retired(let reason) = row.stage {
                retired.insert(row.key)
                reports.append(RetirementReport(account: row.key, report: .problem(.storeIntegrity(.retired(reason)))))
            }
        }
        for key in shown.subtracting(retired).sorted(by: { $0.rawValue < $1.rawValue }) {
            reports.append(RetirementReport(account: key, report: .clear))
        }
        shown = retired
        return reports
    }
}

/// One report the display asks the health board for, from source `custody`.
package struct RetirementReport: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// Its retirement, or the clear of one shown before.
    package let report: SourceReport

    /// `report` for `account`.
    package init(account: AccountKey, report: SourceReport) {
        self.account = account
        self.report = report
    }
}
