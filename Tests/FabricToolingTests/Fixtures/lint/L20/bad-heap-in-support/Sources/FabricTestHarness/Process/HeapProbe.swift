/// A harness helper that reads the live heap and runs the footprint tool for the tests that import it.
package enum HeapProbe {
    /// The live heap.
    package static func live() -> Int { OwnHeap.bytesInUse() }

    /// The footprint tool's report of a process.
    package static func report(pid: Int32) -> [String] { ["/usr/bin/footprint", "\(pid)"] }
}
