package import Foundation

/// Writes an export's lines to its file through a 64 KB buffer, so neither the whole export nor one write per line
/// is held or issued.
final class LogExportWriter {
    /// The size at which the buffer is written out.
    private static let flushSize = 64 * 1_024

    /// The open file.
    private let handle: FileHandle
    /// Lines not written yet.
    private var buffer = Data()

    /// A writer of a new, empty `destination` (an existing file is replaced).
    init(destination: URL) throws(LogExportError) {
        guard FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: Data()) else {
            throw .destinationUnwritable
        }
        do {
            handle = try FileHandle(forWritingTo: destination)
        } catch {
            throw .destinationUnwritable
        }
        buffer.reserveCapacity(Self.flushSize)
    }

    /// Appends one line.
    func append(_ line: String) throws(LogExportError) {
        buffer.append(contentsOf: line.utf8)
        if buffer.count >= Self.flushSize {
            try flush()
        }
    }

    /// Writes what is buffered and closes the file.
    func finish() throws(LogExportError) {
        try flush()
        do {
            try handle.close()
        } catch {
            throw .destinationUnwritable
        }
    }

    /// Writes the buffer out.
    private func flush() throws(LogExportError) {
        guard !buffer.isEmpty else {
            return
        }
        do {
            try handle.write(contentsOf: buffer)
        } catch {
            throw .destinationUnwritable
        }
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Reads an export file line by line through a 64 KB buffer.
final class LogExportLineReader {
    /// The size of one read.
    private static let chunkSize = 64 * 1_024

    /// The open file.
    private let handle: FileHandle
    /// Bytes read but not returned yet.
    private var pending = Data()
    /// Whether the file has no more bytes.
    private var source: ReadSource = .more

    /// A reader of `file`.
    init(file: URL) throws(LogExportError) {
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch {
            throw .inputUnreadable
        }
    }

    /// The next line with its line break, or none at the end; a last line without a break is returned with one.
    func next() throws(LogExportError) -> String? {
        while true {
            if let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = pending[pending.startIndex...end]
                pending = Data(pending[pending.index(after: end)...])
                return String(decoding: line, as: UTF8.self)
            }
            switch source {
            case .exhausted:
                guard !pending.isEmpty else {
                    return nil
                }
                defer { pending = Data() }
                return String(decoding: pending, as: UTF8.self) + "\n"
            case .more:
                let chunk: Data?
                do {
                    chunk = try handle.read(upToCount: Self.chunkSize)
                } catch {
                    throw .inputUnreadable
                }
                guard let chunk, !chunk.isEmpty else {
                    source = .exhausted
                    try? handle.close()
                    continue
                }
                pending.append(chunk)
            }
        }
    }
}

/// Whether a reader's file has more bytes.
enum ReadSource {
    /// More may follow.
    case more
    /// The end was reached.
    case exhausted
}

/// Merges export files by timestamp (PN 1.14: the app's and the agent's per-process exports of a user who is not an
/// administrator), streaming: one line per input is held at a time.
///
/// Lines compare by their first field, the fixed-width UTC timestamp, as text; lines with equal timestamps keep the
/// order of their inputs, and each input's own order is kept.
///
/// ```swift
/// let lines = try await LogExportMerge.merge([appFile, agentFile], into: exportFile)
/// ```
package enum LogExportMerge {
    /// Writes the lines of `inputs` to `destination` in timestamp order and returns their number.
    @concurrent package static func merge(_ inputs: [URL], into destination: URL) async throws(LogExportError) -> Int {
        var readers: [LogExportLineReader] = []
        for input in inputs {
            readers.append(try LogExportLineReader(file: input))
        }
        var heads: [String?] = []
        for reader in readers {
            heads.append(try reader.next())
        }
        let writer = try LogExportWriter(destination: destination)
        var count = 0
        while let index = earliest(heads) {
            if let line = heads[index] {
                try writer.append(line)
                count &+= 1
            }
            heads[index] = try readers[index].next()
        }
        try writer.finish()
        return count
    }

    /// The input whose current line has the earliest timestamp, the first such input on ties.
    private static func earliest(_ heads: [String?]) -> Int? {
        var best: (index: Int, key: Substring)?
        for (index, head) in heads.enumerated() {
            guard let head else {
                continue
            }
            let key = head.prefix { $0 != "\t" }
            if best.map({ key < $0.key }) ?? true {
                best = (index, key)
            }
        }
        return best?.index
    }
}
