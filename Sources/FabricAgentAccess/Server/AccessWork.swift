internal import Synchronization

/// The reads of the catalog and of the grant set the server made (agent access 17.3's `accessWork`, CR-W12-109): a
/// listing, a call's tool lookup and a resource listing or read each read the catalog once, and each standing the
/// grant directory answers reads the grant set once, whether or not its reading was cached. The counted tests of AA-B5,
/// AA-B8 and AA-B11 subtract two readings to hold a request to its reads; nothing decides on them.
///
/// ```swift
/// let before = service.work.reading
/// _ = await client.request(2, toolsList)
/// let read = service.work.reading - before   // AccessWorkReading(catalogReads: 1, grantSetReads: 1)
/// ```
package final class AccessWork: Sendable {
    /// The catalog reads.
    private let catalogReads = Atomic<Int64>(0)
    /// The grant-set reads.
    private let grantSetReads = Atomic<Int64>(0)

    /// Nothing read yet.
    package init() {}

    /// What was read so far.
    package var reading: AccessWorkReading {
        AccessWorkReading(catalogReads: catalogReads.load(ordering: .relaxed), grantSetReads: grantSetReads.load(ordering: .relaxed))
    }

    /// The catalog was read once.
    func catalogRead() {
        catalogReads.add(1, ordering: .relaxed)
    }

    /// The grant set was read once.
    func grantSetRead() {
        grantSetReads.add(1, ordering: .relaxed)
    }
}

/// One reading of `AccessWork`, or the difference of two.
package struct AccessWorkReading: Sendable, Hashable {
    /// Catalog reads.
    package let catalogReads: Int64
    /// Grant-set reads.
    package let grantSetReads: Int64

    /// A reading of its counts.
    package init(catalogReads: Int64, grantSetReads: Int64) {
        self.catalogReads = catalogReads
        self.grantSetReads = grantSetReads
    }

    /// Nothing read.
    package static let zero = AccessWorkReading(catalogReads: 0, grantSetReads: 0)

    /// The reads between `earlier` and `later`.
    package static func - (later: AccessWorkReading, earlier: AccessWorkReading) -> AccessWorkReading {
        AccessWorkReading(catalogReads: later.catalogReads &- earlier.catalogReads, grantSetReads: later.grantSetReads &- earlier.grantSetReads)
    }
}
