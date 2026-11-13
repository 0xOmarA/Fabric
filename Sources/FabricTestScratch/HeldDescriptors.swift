package import Foundation

/// The descriptors this test process holds open on one file, as the kernel reports them to `lsof`: an independent side,
/// what an observer of the real app reads. Each descriptor's access mode is `r` (read only), `w` (write only) or `u`
/// (read and write).
///
/// On an account store, a SQLite connection that can write holds both the database file and its write-ahead log open
/// for writing, while a read-only connection holds both read only. A read-write descriptor on the database file alone
/// is one SQLite parked when it closed a writer connection beside read-only connections of the same process (closing
/// it would drop the process's locks on the file); no connection uses it, and SQLite closes it once the last connection
/// of the process on that file closes.
///
/// ```swift
/// let store = try HeldDescriptors.held(on: paths.store)
/// let log = try HeldDescriptors.held(on: URL(filePath: paths.store.path(percentEncoded: false) + "-wal"))
/// #expect(log.writable == 0)
/// ```
package struct HeldDescriptors: Equatable, CustomStringConvertible, Sendable {
    /// The access mode of every descriptor on the file, in `lsof`'s order.
    package let modes: [Character]

    /// The descriptors that can write the file.
    package var writable: Int {
        modes.filter { $0 == "u" || $0 == "w" }.count
    }

    /// The descriptors that can only read it.
    package var readOnly: Int {
        modes.filter { $0 == "r" }.count
    }

    /// The modes, as `lsof` prints them.
    package var description: String {
        "[\(String(modes))]"
    }

    /// The descriptors this process holds on `file` now.
    package static func held(on file: URL) throws -> HeldDescriptors {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-n", "-P", "-a", "-p", String(ProcessInfo.processInfo.processIdentifier), "-F", "fa", "--", file.path(percentEncoded: false)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // `lsof` exits 1 when the process holds nothing on the file; any other status is a failure to read.
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw HeldDescriptorsFailure.lsof(process.terminationStatus)
        }
        let modes = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line -> Character? in
            guard line.first == "a", let mode = line.dropFirst().first else {
                return nil
            }
            return mode
        }
        return HeldDescriptors(modes: modes)
    }

    /// The descriptors this process holds on the write-ahead log of the database `file`.
    package static func held(onLogOf file: URL) throws -> HeldDescriptors {
        try held(on: URL(filePath: file.path(percentEncoded: false) + "-wal"))
    }
}

/// Why the descriptors could not be read.
package enum HeldDescriptorsFailure: Error, Equatable {
    /// `lsof` ended with this status.
    case lsof(Int32)
}

/// The files this test process holds open, as the kernel names them to `lsof`, whatever became of their paths since: a
/// file deleted while open keeps the name it was last reached by.
package enum OpenFiles {
    /// The names of the files this process holds open whose name contains `fragment`, each with its access mode.
    package static func named(containing fragment: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-n", "-P", "-p", String(ProcessInfo.processInfo.processIdentifier), "-F", "an"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw HeldDescriptorsFailure.lsof(process.terminationStatus)
        }
        var mode = " "
        var names: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            switch line.first {
            case "f": mode = " "
            case "a": mode = String(line.dropFirst())
            case "n" where line.contains(fragment): names.append("\(mode) \(line.dropFirst())")
            default: continue
            }
        }
        return names
    }
}
