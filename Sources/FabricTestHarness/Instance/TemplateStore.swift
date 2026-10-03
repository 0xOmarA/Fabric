package import Foundation

/// Template databases built once per run and cloned for every instance.
///
/// A fresh tuwunel database takes about a second to create (RocksDB setup, admin room); an APFS clone of a
/// finished one takes milliseconds, so the first instance of a (server name, admin room) pair builds the
/// template and every later one, concurrent or not, waits for it or reuses it (ES 1.13.1).
package actor TemplateStore {
    /// The store of this process.
    package static let shared = TemplateStore()

    /// Templates by key.
    private var entries: [String: Entry] = [:]

    /// A template that is being built or is ready.
    private enum Entry {
        /// A caller is building it; others wait here.
        case building(waiters: [CheckedContinuation<Result<URL, HarnessFailure>, Never>])
        /// The finished database folder.
        case ready(URL)
    }

    /// An empty store.
    package init() {}

    /// The database folder of template `key`, built by `build` when no caller has built it yet.
    ///
    /// Only one `build` runs per key; callers that arrive meanwhile wait for its result, and a failed build is
    /// forgotten so the next caller may try again.
    package func template(
        key: String, build: () async throws(HarnessFailure) -> URL
    ) async throws(HarnessFailure) -> URL {
        switch entries[key] {
        case .ready(let url):
            return url
        case .building:
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<URL, HarnessFailure>, Never>) in
                guard case .building(var waiters) = entries[key] else {
                    return continuation.resume(returning: .failure(.timedOut(what: "template \(key) vanished")))
                }
                waiters.append(continuation)
                entries[key] = .building(waiters: waiters)
            }
            return try result.get()
        case .none:
            entries[key] = .building(waiters: [])
            let result: Result<URL, HarnessFailure>
            do {
                result = .success(try await build())
            } catch {
                result = .failure(error)
            }
            finish(key: key, with: result)
            return try result.get()
        }
    }

    /// Records the outcome of a build and wakes its waiters.
    private func finish(key: String, with result: Result<URL, HarnessFailure>) {
        guard case .building(let waiters) = entries[key] else {
            return
        }
        switch result {
        case .success(let url): entries[key] = .ready(url)
        case .failure: entries[key] = nil
        }
        for waiter in waiters {
            waiter.resume(returning: result)
        }
    }
}
