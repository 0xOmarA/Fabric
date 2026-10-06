import Foundation
import Synchronization

/// File-system and concurrency helpers of the facility's tests.
enum Scratch {
    /// Whether anything exists at `url`.
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// The sorted names inside a folder.
    static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    /// The inode number of the file at `url`.
    static func inode(of url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    /// The inode number of the file open on `descriptor` in this process, or `nil` when the descriptor closed in
    /// the meantime or is no file (`/dev/fd/<n>` reports the open file's own inode).
    static func inode(ofDescriptor descriptor: Int32) -> UInt64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: "/dev/fd/\(descriptor)")
        return (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    /// The descriptors open in this process.
    static func openDescriptors() -> [Int32] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []).compactMap { Int32($0) }
    }

    /// Kills this process with `SIGKILL` and never returns.
    ///
    /// `kill` can return before a signal sent to the own process takes it down: on Darwin another thread may
    /// receive it while the caller runs on. An exit-test body that then returned would make Swift Testing end the
    /// child with `EXIT_SUCCESS`, which on a loaded machine sometimes beats the signal, so the caller waits for
    /// the signal in `awaitTermination()` instead; the `Never` result makes falling off the end a compile error.
    static func killItselfNow() -> Never {
        kill(getpid(), SIGKILL)
        awaitTermination()
    }

    /// Blocks the calling thread until a signal ends the process.
    ///
    /// `pause` returns only after a handled signal ran its handler, which does not end the process, so the loop
    /// waits again; a signal whose default action terminates never lets it return at all.
    static func awaitTermination() -> Never {
        while true {
            pause()
        }
    }

    /// Suspends until the current task is cancelled, then throws `CancellationError`.
    ///
    /// An `AsyncStream` that never yields ends its iteration when the iterating task is cancelled, so no timer
    /// is involved; the continuation is kept alive so the stream cannot finish on its own.
    static func untilCancelled() async throws {
        let (never, keepOpen) = AsyncStream<Never>.makeStream()
        for await _ in never {}
        withExtendedLifetime(keepOpen) {}
        try Task.checkCancellation()
    }
}

/// Suspends every arriving task until `count` tasks have arrived, so concurrent bodies provably overlap.
///
/// A cancelled arrival returns at once, so a sibling that failed (and cancelled the group) never leaves the others
/// waiting forever: the test then fails instead of hanging.
actor Latch {
    /// Arrivals still missing.
    private var missing: Int
    /// Tasks waiting for the last arrival, by arrival number.
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Numbers the arrivals.
    private var arrivals = 0

    /// A latch that opens after `count` arrivals.
    init(count: Int) {
        missing = count
    }

    /// Arrives and returns once every task has arrived or this task is cancelled.
    func arrive() async {
        missing -= 1
        arrivals += 1
        let number = arrivals
        if missing <= 0 {
            waiting.values.forEach { $0.resume() }
            waiting = [:]
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiting[number] = continuation
                }
            }
        } onCancel: {
            Task { await self.release(number) }
        }
    }

    /// Lets one cancelled arrival go.
    private func release(_ number: Int) {
        waiting.removeValue(forKey: number)?.resume()
    }
}

/// A Perl process holding an exclusive `flock` on a file until its standard input closes: another live process
/// holding a scratch lock.
struct LockHolder {
    /// The Perl process.
    let process: Process
    /// Its standard input; closing it ends the process.
    let input: Pipe

    /// The holder's program: lock the file named by the first argument, say so, wait for the end of input.
    private static let program = """
        use Fcntl qw(:flock);
        open(my $lock, "<", $ARGV[0]) or die "open: $!";
        flock($lock, LOCK_EX | LOCK_NB) or die "flock: $!";
        $| = 1;
        print "locked\\n";
        my $line = <STDIN>;
        exit 0;
        """

    /// Starts a holder of `lock` and returns once it holds the lock (it prints `locked`).
    static func start(holding lock: URL) throws -> LockHolder {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = ["-e", program, lock.path(percentEncoded: false)]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var received = Data()
        while !received.contains(UInt8(ascii: "\n")) {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else {
                break
            }
            received.append(chunk)
        }
        guard String(decoding: received, as: UTF8.self) == "locked\n" else {
            process.terminate()
            process.waitUntilExit()
            throw HolderError.didNotLock(String(decoding: received, as: UTF8.self))
        }
        return LockHolder(process: process, input: input)
    }

    /// Closes the holder's input and waits for it to exit, which releases the lock.
    func finish() throws {
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// Why a holder could not be started.
    enum HolderError: Error {
        /// The holder ended or printed something else before taking the lock.
        case didNotLock(String)
    }
}
