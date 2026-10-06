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
    package static let pieceSize = 256 * 1024

    /// Opens the file at `url` for reading.
    package init(opening url: URL) throws(KeyFileError) {
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .unreadable(url.lastPathComponent)
        }
    }

    /// The next piece, or an empty array at the end of the file.
    package func next() throws(KeyFileError) -> [UInt8] {
        do {
            return Array(try handle.read(upToCount: Self.pieceSize) ?? Data())
        } catch {
            throw .readFailed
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
