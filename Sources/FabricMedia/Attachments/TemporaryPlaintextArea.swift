package import Foundation

/// `TMPDIR/Fabric-<pid>/`: the only place decrypted attachment bytes are ever written (ES 1.5.6, 1.5.7).
///
/// The folder is `0700` and every file in it `0600` with a random name. Files are deleted when their consumer
/// closes them (`TemporaryPlaintext.close()`), the whole folder at quit (`removeAll()`), and folders of
/// processes that no longer run by the launch sweep (`sweepStale()`), so a crash leaves plaintext behind
/// only until the next launch. Nothing under `accounts/` or the media cache ever holds plaintext of an
/// encrypted room (attack R2-NOTIFICATIONS-17).
///
/// ```swift
/// let area = TemporaryPlaintextArea.current
/// let file = try area.create()
/// defer { file.close() }
/// ```
package struct TemporaryPlaintextArea: Sendable, Equatable {
    /// The folder of this process.
    package let directory: URL
    /// The folder the per-process folders live in.
    let root: URL

    /// The prefix of every per-process folder.
    static let prefix = "Fabric-"

    /// The area of this process in the user's temporary folder.
    package static var current: TemporaryPlaintextArea {
        TemporaryPlaintextArea(root: FileManager.default.temporaryDirectory, processID: ProcessInfo.processInfo.processIdentifier)
    }

    /// The area of process `processID` under `root` (tests pass a scratch root).
    package init(root: URL, processID: Int32) {
        self.root = root
        directory = root.appending(path: "\(Self.prefix)\(processID)", directoryHint: .isDirectory)
    }

    /// A new empty `0600` file with a random name, in a `0700` folder.
    package func create() throws(MediaStorageFailure) -> TemporaryPlaintext {
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw MediaStorageFailure(fileError: error)
        }
        let url = directory.appending(path: RandomName.make(), directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw MediaStorageFailure.probe(directory)
        }
        return TemporaryPlaintext(url: url)
    }

    /// Deletes this process's folder (at quit).
    package func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Deletes the folders of processes that no longer run (the launch sweep); returns how many it deleted.
    @discardableResult
    package func sweepStale() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        let stale = names.filter { name in
            guard name.hasPrefix(Self.prefix), let pid = Int32(name.dropFirst(Self.prefix.count)) else {
                return false
            }
            return ProcessLiveness.of(pid) == .gone
        }
        stale.forEach { try? FileManager.default.removeItem(at: root.appending(path: $0, directoryHint: .isDirectory)) }
        return stale.count
    }
}

/// One plaintext file in the temporary area; its consumer deletes it with `close()`.
package struct TemporaryPlaintext: Sendable, Hashable {
    /// The file.
    package let url: URL

    /// Deletes the file.
    package func close() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Random file names: 16 random bytes in lower-case hexadecimal, so a name reveals nothing about the content
/// (attack R2-NOTIFICATIONS-17).
enum RandomName {
    /// A fresh name.
    static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }.map(Hex.byte).joined()
    }
}

/// Lower-case hexadecimal.
enum Hex {
    /// The two digits of `byte`.
    static func byte(_ byte: UInt8) -> String {
        let digits = Array("0123456789abcdef")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }
}

/// Whether a process still runs.
enum ProcessLiveness: Equatable {
    /// It runs (or exists under another user).
    case running
    /// No process has the ID.
    case gone

    /// The liveness of `pid`, by `kill(pid, 0)`: `ESRCH` is the only answer that proves it is gone.
    static func of(_ pid: Int32) -> ProcessLiveness {
        guard pid > 0 else {
            return .running
        }
        return kill(pid, 0) == 0 || errno != ESRCH ? .running : .gone
    }
}
