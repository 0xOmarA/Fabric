package import FabricCore
package import FabricStore

/// The account owner's side of the search file (`docs/research/search-spec-proposal.md#the-search-engine-contract`, `docs/research/search-spec-proposal.md#the-search-engine-contract`
/// section 2): what the owner of an account runs while the switch chose the search file, given through the seam because
/// nothing that composes the owner may name the engine (backbone G10). One per account and owner, made when the
/// account's store is composed:
/// - `stage` joins the store's projections before the store's writer opens, so every store transaction that changes a
///   searchable message leaves its outbox row in the same transaction;
/// - `run` keeps the file current once the owner holds the file: the outbox redone once, a drain after each store
///   commit, and the move of the account's history at its pace, until the owner's task ends;
/// - `signOut` empties the file before the account's folder goes.
package protocol SearchFileOwner: Sendable {
    /// The store projection that writes the outbox (the writer's stage).
    var stage: any Projection { get }
    /// Keeps `handle`'s file current and moves the account into it until the calling task is cancelled.
    func run(_ work: SearchFileOwnerWork) async
    /// Empties the file and truncates its log at sign-out.
    func signOut() async
}

/// What the owner hands its search file's work.
package struct SearchFileOwnerWork: Sendable {
    /// The owner's search file.
    package let handle: SearchFileHandle
    /// The account store's readers (the store alone, for planning).
    package let readers: ReaderPool
    /// The account store's writer for the move's completion stamp.
    package let storeState: any SearchFileStateWriting
    /// Decrypted payloads of encrypted messages.
    package let plaintext: any SearchPlaintextSource
    /// The homeserver's receive clock, which bounds document keys.
    package let clock: any SearchReceiveClock
    /// The store's commits, every one (`ChangeFeed.subscribeToEveryCommit`): a tracked wakeup after each, coalesced.
    package let commits: ChangeSubscription
    /// What the move's pace reads, and how it waits.
    package let world: any SearchMoveWorld
    /// The owner's activity, so the work's own tasks are tracked as the owner's (a manual clock sees them idle).
    package let activity: Activity

    /// Work from its parts.
    package init(
        handle: SearchFileHandle, readers: ReaderPool, storeState: any SearchFileStateWriting, plaintext: any SearchPlaintextSource,
        clock: any SearchReceiveClock, commits: ChangeSubscription, world: any SearchMoveWorld, activity: Activity
    ) {
        self.handle = handle
        self.readers = readers
        self.storeState = storeState
        self.plaintext = plaintext
        self.clock = clock
        self.commits = commits
        self.world = world
        self.activity = activity
    }
}

extension MessageSearchEngines {
    /// The owner's side of the search file of the account of `user`: nil unless the switch chose the search file and the
    /// process links its engine, so a process on today's engine adds nothing to the store and runs nothing.
    package func owner(account: AccountKey, user: UserId) -> (any SearchFileOwner)? {
        switch choice {
        case .searchFile: searchFileEngine.flatMap { $0.owner(account: account, user: user) }
        case .blindIndex: nil
        }
    }
}
