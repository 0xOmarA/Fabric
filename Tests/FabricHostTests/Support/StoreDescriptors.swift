import Foundation

/// The descriptors this test process holds open on one file, as the kernel reports them to `lsof` (an independent side:
/// what the acceptance row F6 and an observer of the real app read). Each descriptor's access mode is `r` (read only),
/// `w` (write only) or `u` (read and write); a descriptor that can write the file is a writer, whichever SQLite connection
/// opened it and whether one still uses it.
struct StoreDescriptors: Equatable, CustomStringConvertible {
    /// The access mode of every descriptor on the file, in `lsof`'s order.
    let modes: [Character]

    /// The descriptors that can write the file.
    var writers: Int {
        modes.filter { $0 == "u" || $0 == "w" }.count
    }

    /// The descriptors that can only read it.
    var readers: Int {
        modes.filter { $0 == "r" }.count
    }

    /// The modes, as `lsof` prints them.
    var description: String {
        "[\(String(modes))]"
    }

    /// The descriptors this process holds on `file` now.
    static func held(on file: URL) throws -> StoreDescriptors {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-n", "-P", "-a", "-p", String(ProcessInfo.processInfo.processIdentifier), "-F", "fa", "--", file.path(percentEncoded: false)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // `lsof` exits 1 when the process holds nothing on the file; anything else it could not answer is a failure.
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            throw StoreDescriptorsFailure.lsof(process.terminationStatus)
        }
        let modes = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line -> Character? in
            guard line.first == "a", let mode = line.dropFirst().first else {
                return nil
            }
            return mode
        }
        return StoreDescriptors(modes: modes)
    }
}

/// Why the descriptors could not be read.
enum StoreDescriptorsFailure: Error, Equatable {
    /// `lsof` ended with this status.
    case lsof(Int32)
}
