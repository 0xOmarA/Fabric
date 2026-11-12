package import Foundation

/// The file the user chose for a key export or import (EI 1.31), written and read in bounded pieces so memory
/// stays one piece whatever the file's size.
///
/// The writer creates the file (replacing one the save panel confirmed) and appends; the reader reads forward
/// from the start, and can start over for the second pass of an import. Every failure is typed, so a job reports
/// it to the user instead of guessing.
///
/// ```swift
/// let output = try KeyFileWriter(creating: url)
/// try output.append(bytes)
/// try output.close()
/// ```
package final class KeyFileWriter: Sendable {
    /// The open file.
    private let handle: FileHandle

    /// Creates (or truncates) the file at `url` for writing.
    package init(creating url: URL) throws(KeyFileError) {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw .unwritable(url.lastPathComponent)
        }
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw .unwritable(url.lastPathComponent)
        }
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

    /// Flushes and closes the file.
    package func close() throws(KeyFileError) {
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            throw .writeFailed
        }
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
            throw .unreadable(url.lastPathComponent)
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
package enum KeyFileError: Error, Sendable, Equatable {
    /// The file could not be created or opened for writing; the name is the file's last path component.
    case unwritable(String)
    /// The file could not be opened for reading; the name is the file's last path component.
    case unreadable(String)
    /// A write failed (disk full, the volume went away).
    case writeFailed
    /// A read failed.
    case readFailed
}

extension KeyFileError: CustomStringConvertible, CustomDebugStringConvertible {
    /// The case alone: the file's name is what the user typed, so it never reaches a log line through an error that
    /// carries it (`key export failed: file(unwritable)`; backbone 7.2).
    package var description: String {
        switch self {
        case .unwritable: "unwritable"
        case .unreadable: "unreadable"
        case .writeFailed: "writeFailed"
        case .readFailed: "readFailed"
        }
    }

    /// `description`, which an enclosing error's printing uses for its payload.
    package var debugDescription: String {
        description
    }
}
