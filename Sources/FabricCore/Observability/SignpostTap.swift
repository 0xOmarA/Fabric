#if DEBUG
    internal import Synchronization

    /// Every interval `Signposts.begin` begins in this process while the tap listens, and each one's end: the in-process
    /// oracle that the intervals the logging rules name are begun where their work runs and always ended, which the
    /// unified log cannot be (backbone 7.6; docs/TESTING.md rule 2) and which no test may read with Instruments.
    /// Debug builds only; it hears intervals whatever `FABRIC_SIGNPOSTS` says, since the switch decides what reaches the
    /// unified log, not which code begins an interval.
    ///
    /// A tap hears every interval of the process, other tests' included; a test filters by name and counts its own work.
    ///
    /// ```swift
    /// let heard = await SignpostTap.listen { tap in
    ///     try await rig.run()
    ///     return tap.begun
    /// }
    /// #expect(heard.contains(.syncCommit))
    /// ```
    package final class SignpostTap: Sendable {
        /// The taps listening now.
        private static let taps = Mutex<[SignpostTap]>([])

        /// What this tap heard, in order.
        private let heard = Mutex<[SignpostRecord]>([])

        /// A tap that hears nothing until `listen` adds it.
        private init() {}

        /// Runs `body` with a tap that hears every interval begun or ended from its start until `body` returns.
        package static func listen<Result, Failure: Error>(
            isolation: isolated (any Actor)? = #isolation, _ body: (SignpostTap) async throws(Failure) -> Result
        ) async throws(Failure) -> Result {
            let tap = SignpostTap()
            taps.withLock { $0.append(tap) }
            defer { taps.withLock { $0.removeAll { $0 === tap } } }
            return try await body(tap)
        }

        /// Every record heard so far.
        package var records: [SignpostRecord] {
            heard.withLock { $0 }
        }

        /// The intervals begun so far, in order.
        package var begun: [SignpostInterval] {
            records.compactMap { record in
                switch record {
                case .began(let interval): interval
                case .ended: nil
                }
            }
        }

        /// The intervals ended so far, in order.
        package var ended: [SignpostInterval] {
            records.compactMap { record in
                switch record {
                case .began: nil
                case .ended(let interval): interval
                }
            }
        }

        /// Tells every listening tap that `record` happened.
        static func note(_ record: SignpostRecord) {
            let listening = taps.withLock { $0 }
            for tap in listening {
                tap.heard.withLock { $0.append(record) }
            }
        }
    }

    /// One thing a `SignpostTap` heard.
    package enum SignpostRecord: Sendable, Equatable {
        /// `Signposts.begin` began the interval.
        case began(SignpostInterval)
        /// `ActiveSignpost.end` ended it.
        case ended(SignpostInterval)
    }
#endif
