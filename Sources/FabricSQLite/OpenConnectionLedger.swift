#if DEBUG
    internal import Foundation
    internal import Synchronization

    /// Debug builds only: while a test records, every SQLite connection the process opens, with its file and the frames
    /// of Fabric's code that opened it, until it closes. A test that finds a file still held after it should have been
    /// let go of (a wiped account's store, its media index) names who opened each connection on it, so a holder that
    /// came back is read off the failure instead of searched for. Recording costs a stack walk per open, so it is off
    /// until a test turns it on, and it never exists in a release build.
    ///
    /// ```swift
    /// OpenConnectionLedger.record(true)
    /// // ... the scenario ...
    /// #expect(OpenConnectionLedger.open(onFilesContaining: key.rawValue).isEmpty)
    /// ```
    package enum OpenConnectionLedger {
        /// The connections open now, while recording, and whether it records.
        private static let state = Mutex(LedgerState())

        /// Starts or stops recording; stopping forgets what was recorded.
        package static func record(_ on: Bool) {
            state.withLock { state in
                state.recording = on
                if !on {
                    state.open = [:]
                }
            }
        }

        /// Notes that `connection` opened `path`, when recording.
        static func opened(_ connection: ObjectIdentifier, path: String) {
            guard state.withLock({ $0.recording }) else {
                return
            }
            let frames = Self.fabricFrames(Thread.callStackSymbols)
            state.withLock { $0.open[connection] = OpenRecord(path: path, frames: frames) }
        }

        /// Notes that `connection` closed.
        static func closed(_ connection: ObjectIdentifier) {
            _ = state.withLock { $0.open.removeValue(forKey: connection) }
        }

        /// Every connection open now on a file whose path contains `fragment`: its file's name and the frames that opened
        /// it, innermost first.
        package static func open(onFilesContaining fragment: String) -> [String] {
            state.withLock { $0.open.values.filter { $0.path.contains(fragment) } }.map { record in
                "\(URL(fileURLWithPath: record.path).lastPathComponent) opened by \(record.frames.joined(separator: " < "))"
            }.sorted()
        }

        /// The frames of Fabric's code above the connection's own modules (FabricSQLite and FabricStore's openers), at
        /// most eight, each the symbol as the runtime names it.
        private static func fabricFrames(_ symbols: [String]) -> [String] {
            let named = symbols.compactMap { line -> String? in
                let fields = line.split(separator: " ", omittingEmptySubsequences: true)
                guard fields.count >= 4 else {
                    return nil
                }
                return String(fields[3])
            }
            let fabric = named.filter { $0.contains("Fabric") && !$0.contains("12FabricSQLite") && !$0.contains("OpenConnectionLedger") }
            let above = fabric.drop { $0.contains("11FabricStore") }
            return Array((above.isEmpty ? fabric[...] : above).prefix(8))
        }
    }

    /// What the ledger holds.
    private struct LedgerState {
        /// Whether opens are recorded.
        var recording = false
        /// The connections open now.
        var open: [ObjectIdentifier: OpenRecord] = [:]
    }

    /// One open connection.
    private struct OpenRecord {
        /// The file.
        let path: String
        /// The frames that opened it.
        let frames: [String]
    }
#endif
