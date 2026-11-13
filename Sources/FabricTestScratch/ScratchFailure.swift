package import Foundation
internal import System

/// Why the scratch facility could not provide a folder.
///
/// Every case names the path involved, so a failing test says which folder of the repository it could not use
/// instead of failing later on a missing file.
package enum ScratchFailure: Error, Sendable, Equatable {
    /// `FABRIC_TEST_SCRATCH_ROOT` holds a relative path; a relative root would follow the working folder of
    /// whichever process reads it, so parallel processes could disagree about where their siblings live.
    case rootOverrideNotAbsolute(String)
    /// A folder (the root, a process folder or a scope folder) could not be created.
    case folderUnavailable(URL, ScratchSystemError)
    /// The lock file guarding a process folder could not be created, opened or locked.
    case lockUnavailable(URL, ScratchSystemError)
    /// Every attempt to claim a process folder lost a race with a sweep of another process; claiming normally
    /// needs one attempt, so this means something keeps deleting the root's entries.
    case processFolderContended(URL)
    /// A folder inside the enclosing scope was asked for outside every scope (no `withScratchDirectory` and no
    /// `.scratchDirectory` trait encloses the calling task, or the work runs in a detached task).
    case outsideScope
    /// A root was named for this process's first use of the facility (`ProcessScratch.useRoot(_:)`) after that use had
    /// already claimed a folder in another root, so the named root would never be used.
    case rootNamedAfterFirstUse(URL)
}

/// The system error behind a scratch failure, comparable in tests.
package enum ScratchSystemError: Error, Sendable, Equatable {
    /// A POSIX call failed with this `errno`.
    case posix(Int32)
    /// A Foundation call failed with this error domain and code.
    case foundation(domain: String, code: Int)

    /// The comparable form of an error thrown by Foundation or System.
    init(_ error: any Error) {
        if let posix = error as? Errno {
            self = .posix(posix.rawValue)
            return
        }
        let bridged = error as NSError
        self = .foundation(domain: bridged.domain, code: bridged.code)
    }
}

/// The failure of a scope: either the scratch facility could not provide its folder, or the body threw.
///
/// Keeping the two apart lets a caller with a typed error of its own fold the facility's failure into it
/// (`folded`) without losing the body's error.
package enum ScratchScopeFailure<Failure: Error>: Error {
    /// The scope's folder could not be created; the body never ran.
    case scratch(ScratchFailure)
    /// The body threw this error; the folder is already deleted.
    case body(Failure)

    /// The body's own error, or the facility's failure turned into the body's error type by `convert`.
    ///
    /// ```swift
    /// } catch {
    ///     throw error.folded { .scratchUnavailable($0) }
    /// }
    /// ```
    package func folded(_ convert: (ScratchFailure) -> Failure) -> Failure {
        switch self {
        case .scratch(let failure): convert(failure)
        case .body(let failure): failure
        }
    }
}

/// Scope failures compare equal when their parts do, so tests can assert on the exact failure.
extension ScratchScopeFailure: Equatable where Failure: Equatable {}
