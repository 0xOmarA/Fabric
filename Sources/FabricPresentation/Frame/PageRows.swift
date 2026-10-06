package import FabricStore
package import FabricSync

/// How many rows a view-model page reads: clamped into DC's page bounds (1 to `PageLimit.maximum`) when it is made,
/// so a view that asks for more than a page may hold gets the largest page instead of a failure.
///
/// DC's `PageLimit` refuses values outside its bounds with a typed error; presentation grows pages arithmetically
/// (60, 120, ...), so it keeps the clamped count and converts it inside the read.
nonisolated package struct PageRows: Sendable, Hashable {
    /// The rows, 1 to `PageLimit.maximum`.
    package let value: Int

    /// `rows` clamped into DC's page bounds.
    package init(clamping rows: Int) {
        value = min(max(rows, 1), PageLimit.maximum)
    }

    /// DC's first page of the room list (DC 2.7 step 2: 60 rows).
    package static let roomListFirstPage = PageRows(clamping: 60)

    /// The page grown by `rows`, still within the bounds.
    package func growing(by rows: Int) -> PageRows {
        PageRows(clamping: value.addingReportingOverflow(rows).overflow ? PageLimit.maximum : value + rows)
    }

    /// DC's limit of this many rows. The clamp makes a refusal impossible; were DC's bounds ever narrowed below
    /// the clamp, the read fails as a store invariant instead of reading a page of another size.
    package func limit() throws(StoreFailure) -> PageLimit {
        do throws(PageLimitError) {
            return try PageLimit(value)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "page of \(value) rows outside DC's bounds"))
        }
    }
}
