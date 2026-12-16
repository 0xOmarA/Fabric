import FabricTestScratch
import Foundation
import Synchronization
import Testing

/// `withScratchDirectory`: a scope's folder lives under this process's folder inside the repository and is gone
/// when the scope ends, however it ends.
struct ScratchScopeTests {
    /// A scope whose body returns leaves nothing behind, and its folder was a real, writable folder under this
    /// process's folder in the scratch root while the body ran.
    @Test func scopeDeletesItsFolderWhenTheBodyReturns() throws {
        let root = try ScratchRoot.resolve(environment: ProcessInfo.processInfo.environment)

        let seen = try withScratchDirectory(named: "returns") { folder in
            try Data("kept until the end".utf8).write(to: folder.appending(path: "file.txt"))
            return Sighting(folder: folder, contents: try Scratch.names(in: folder))
        }
        let process = try TestScratch.processFolder()

        #expect(seen.contents == ["file.txt"])
        #expect(!Scratch.exists(seen.folder))
        #expect(seen.folder.deletingLastPathComponent().standardizedFileURL == process.standardizedFileURL)
        #expect(process.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(seen.folder.lastPathComponent.hasPrefix("returns-"))
    }

    /// A body that throws gets its own error back, wrapped as the body's, and the folder is gone.
    @Test func scopeDeletesItsFolderWhenTheBodyThrows() throws {
        let entered = Mutex<[URL]>([])

        let failure = #expect(throws: ScratchScopeFailure<Marker>.self) {
            try withScratchDirectory(named: "throws") { folder throws(Marker) in
                entered.withLock { $0.append(folder) }
                FileManager.default.createFile(atPath: folder.appending(path: "partial").path(), contents: Data([1]))
                throw Marker(code: 7)
            }
        }
        let folders = entered.withLock { $0 }

        #expect(failure == .body(Marker(code: 7)))
        #expect(folders.count == 1)
        #expect(folders.allSatisfy { !Scratch.exists($0) })
    }

    /// Cancelling the task that runs a scope ends the body with its cancellation error and deletes the folder.
    @Test func scopeDeletesItsFolderWhenItsTaskIsCancelled() async throws {
        let (entered, announce) = AsyncStream<URL>.makeStream()
        let task = Task {
            try await withScratchDirectory(named: "cancelled") { folder in
                announce.yield(folder)
                try await Scratch.untilCancelled()
            }
        }
        var arrivals = entered.makeAsyncIterator()
        let folder = try #require(await arrivals.next())
        let existedBeforeCancel = Scratch.exists(folder)

        task.cancel()
        let outcome = await task.result

        #expect(existedBeforeCancel)
        #expect(!Scratch.exists(folder))
        guard case .failure(let error) = outcome, case .body(let cause)? = error as? ScratchScopeFailure<any Error>
        else {
            Issue.record("expected the body's cancellation error, got \(outcome)")
            return
        }
        #expect(cause is CancellationError)
    }

    /// Scopes that are all open at the same moment, under one label, each get a folder of their own.
    @Test func concurrentScopesGetDistinctFolders() async throws {
        let count = 16
        let everyoneInside = Latch(count: count)

        let sightings = try await withThrowingTaskGroup(of: Sighting.self) { group in
            for _ in 0..<count {
                group.addTask {
                    try await withScratchDirectory(named: "parallel") { folder in
                        try Data().write(to: folder.appending(path: "own"))
                        await everyoneInside.arrive()
                        return Sighting(folder: folder, contents: try Scratch.names(in: folder))
                    }
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }

        #expect(Set(sightings.map(\.folder)).count == count)
        #expect(sightings.allSatisfy { $0.contents == ["own"] })
        #expect(sightings.allSatisfy { !Scratch.exists($0.folder) })
    }

    /// Folders asked for inside a scope live in the scope's folder, are distinct, and go with the scope.
    @Test func newFoldersInsideAScopeGoWithIt() throws {
        let label = "server"

        let seen = try withScratchDirectory(named: "outer") { folder in
            Nested(
                scope: folder, current: try TestScratch.folder(),
                made: [try TestScratch.newFolder(named: label), try TestScratch.newFolder(named: label)])
        }

        #expect(seen.current == seen.scope)
        #expect(Set(seen.made).count == 2)
        #expect(seen.made.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == seen.scope.standardizedFileURL })
        #expect(seen.made.allSatisfy { $0.lastPathComponent.hasPrefix("server-") })
        #expect(!Scratch.exists(seen.scope))
    }

    /// Outside every scope there is no folder to hand out, which is an error rather than a fallback location.
    @Test func folderRequestOutsideEveryScopeIsRefused() {
        let label = "orphan"

        let failure = #expect(throws: ScratchFailure.self) { try TestScratch.newFolder(named: label) }

        #expect(failure == .outsideScope)
    }

    /// A label with slashes, spaces and parentheses (a test name) becomes one readable path component.
    @Test func labelBecomesASinglePathComponent() throws {
        let label = "lint/rejects each(rule:)"

        let folder = try withScratchDirectory(named: label) { $0 }
        let process = try TestScratch.processFolder()

        #expect(folder.deletingLastPathComponent().standardizedFileURL == process.standardizedFileURL)
        #expect(folder.lastPathComponent.hasPrefix("lint-rejects-each-rule--"))
    }
}

/// `ScratchRoot`: the repository's `.build/test-scratch` unless the run names another absolute folder.
struct ScratchRootTests {
    /// Without an override the root is `.build/test-scratch` of the repository this package lives in.
    @Test func rootDefaultsToTheRepositoryBuildFolder() throws {
        let environment: [String: String] = [:]

        let root = try ScratchRoot.resolve(environment: environment)

        #expect(root.lastPathComponent == "test-scratch")
        #expect(root.deletingLastPathComponent().lastPathComponent == ".build")
        #expect(Scratch.exists(root.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Package.swift")))
        #expect(Scratch.exists(root.deletingLastPathComponent().deletingLastPathComponent().appending(path: "scripts/test.sh")))
    }

    /// The run's override wins over the default.
    @Test func rootFollowsTheOverride() throws {
        let elsewhere = ScratchRoot.repository.appending(path: ".build/test-tmp/run-1/test-scratch").path(percentEncoded: false)

        let root = try ScratchRoot.resolve(environment: [ScratchRoot.environmentVariable: elsewhere])

        #expect(root.path(percentEncoded: false) == elsewhere + "/")
    }

    /// A relative override would depend on each process's working folder, so it is refused.
    @Test func relativeOverrideIsRefused() {
        let environment = [ScratchRoot.environmentVariable: "relative/root"]

        let failure = #expect(throws: ScratchFailure.self) { try ScratchRoot.resolve(environment: environment) }

        #expect(failure == .rootOverrideNotAbsolute("relative/root"))
    }
}

/// What a scope body saw of its folder.
struct Sighting: Sendable, Hashable {
    /// The scope's folder.
    let folder: URL
    /// The names inside it at the end of the body.
    let contents: [String]
}

/// The folders a scope body saw and made.
struct Nested: Sendable {
    /// The scope's folder as passed to the body.
    let scope: URL
    /// `TestScratch.folder()` inside the body.
    let current: URL
    /// Folders made with `TestScratch.newFolder(named:)`.
    let made: [URL]
}

/// An error a body throws, to check it comes back unchanged.
struct Marker: Error, Equatable {
    /// Tells markers apart.
    let code: Int
}
