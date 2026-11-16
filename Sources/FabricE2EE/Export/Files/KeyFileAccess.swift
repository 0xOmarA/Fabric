package import Foundation

/// The file the user chose for a key export or import (EI 1.31), written and read in bounded pieces so memory
/// stays one piece whatever the file's size.
///
/// The writer appends to a hidden file of its own beside the destination (`partialFile(of:)`) and, once the file is
/// complete, puts it in the destination's place in one step (`replaceItemAt`): a file the save panel confirmed
/// replacing stays whole until then, and a kill, a quit, a full disk or a failed page leaves it as it was (a failure
/// deletes the hidden file; a kill leaves it, and the next export to the same place starts it over). The
/// reader reads forward from the start, and can start over for the second pass of an import. Every failure is typed,
/// so a job reports it to the user instead of guessing.
///
/// ```swift
/// let output = try KeyFileWriter(creating: url)
/// try output.append(bytes)
/// try output.close()
/// ```
package final class KeyFileWriter: Sendable {
    /// The open file.
    private let handle: FileHandle
    /// Where the bytes go until the file is complete.
    private let partial: URL
    /// The file the user chose.
    private let destination: URL

    /// A writer whose file becomes the file at `url` when it is closed; nothing at `url` changes before.
    package init(creating url: URL) throws(KeyFileError) {
        let manager = FileManager.default
        partial = Self.partialFile(of: url)
        destination = url
        guard manager.createFile(atPath: partial.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw .unwritable
        }
        do {
            handle = try FileHandle(forWritingTo: partial)
        } catch {
            try? manager.removeItem(at: partial)
            throw .unwritable
        }
    }

    /// The hidden file an export to `destination` writes until it is complete: `.<name>.fabric-partial` in the same folder.
    package static func partialFile(of destination: URL) -> URL {
        destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).fabric-partial", directoryHint: .notDirectory)
    }

    /// Appends `bytes`.
    package func append(_ bytes: [UInt8]) throws(KeyFileError) {
        guard !bytes.isEmpty else {
            return
        }
        do {
            try handle.write(contentsOf: Data(bytes))
        } catch {
            throw .writeFailed
        }
    }

    /// Flushes and closes the file, then puts it in the destination's place in one step; a failure deletes the file and
    /// leaves the destination as it was.
    package func close() throws(KeyFileError) {
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            discard()
            throw .writeFailed
        }
        let manager = FileManager.default
        do {
            if manager.fileExists(atPath: destination.path(percentEncoded: false)) {
                _ = try manager.replaceItemAt(destination, withItemAt: partial)
            } else {
                try manager.moveItem(at: partial, to: destination)
            }
        } catch {
            discard()
            throw .writeFailed
        }
    }

    /// Gives the file up (a page failed): it is deleted, and the destination keeps what it had.
    package func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: partial)
    }
}

/// Reads a key export file forward in pieces.
package final class KeyFileReader: Sendable {
    /// The open file.
    private let handle: FileHandle
    /// The bytes read per piece.
    private let pieceBytes: Int

    /// The bytes an import reads per piece in production (`KeyImportLimits.standard`).
    package static let standardPieceBytes = 256 * 1024

    /// Opens the file at `url` for reading `pieceBytes` at a time (at least one).
    package init(opening url: URL, pieceBytes: Int) throws(KeyFileError) {
        self.pieceBytes = max(pieceBytes, 1)
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .unreadable
        }
    }

    /// The next piece, or an empty array at the end of the file.
    ///
    /// `FileHandle` hands each piece over as an autoreleased object; the read runs in its own autorelease pool,
    /// so a pass that reads a whole file inside one job never keeps the pieces it already read (a 300 MB
    /// import otherwise holds the whole file until the job ends).
    package func next() throws(KeyFileError) -> [UInt8] {
        let piece: KeyFilePiece = autoreleasepool {
            do {
                return .bytes(Array(try handle.read(upToCount: pieceBytes) ?? Data()))
            } catch {
                return .failed
            }
        }
        switch piece {
        case .bytes(let bytes): return bytes
        case .failed: throw .readFailed
        }
    }

    /// Goes back to the start of the file.
    package func rewind() throws(KeyFileError) {
        do {
            try handle.seek(toOffset: 0)
        } catch {
            throw .readFailed
        }
    }

    /// Closes the file.
    package func close() {
        try? handle.close()
    }
}

/// What one read of a piece produced.
private enum KeyFilePiece {
    /// The bytes read; empty at the end of the file.
    case bytes([UInt8])
    /// The read failed.
    case failed
}

/// Why the chosen file could not be used.
///
/// No case carries the file's name: it is what the person typed in the save or open panel, and an error reaches log
/// lines through `\(cases:)`, which walks the value's cases and fields rather than its description (backbone 7.2,
/// 7.3). The sheet that started the export or import already knows which file it chose.
package enum KeyFileError: Error, Sendable, Equatable {
    /// The file could not be created or opened for writing.
    case unwritable
    /// The file could not be opened for reading.
    case unreadable
    /// A write failed (disk full, the volume went away).
    case writeFailed
    /// A read failed.
    case readFailed
}
