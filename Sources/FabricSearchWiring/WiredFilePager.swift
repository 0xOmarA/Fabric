internal import FabricCore
internal import FabricSearch
internal import FabricSearchEngine
internal import FabricStore

/// One view's pages of the search file: each page is one snapshot of the account store with the owner's file attached,
/// in which `with:` is resolved, the query built, the use facts read and the reader's page taken; the answer is the
/// reader's page in the seam's terms (`docs/research/search-spec-proposal.md#the-search-engine-contract`).
///
/// A cursor names the file's salt and the reader's own continuation; a cursor of another file (replaced since) or of
/// another engine is `cursorExpired`. A damaged page asks the owner's handle for a new file, once for everyone who met
/// it, and the query fails as `indexDamaged`.
struct WiredFilePager: MessageSearchPaging {
    /// The account's parts.
    let parts: AccountSearchParts
    /// The process's engines.
    let engines: SearchFileEngines

    /// One page of `request`.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        guard let handle = await parts.searchFile() else {
            throw request.after == nil ? SearchFailure.indexDamaged : SearchFailure.cursorExpired
        }
        if request.after == nil {
            // If there is nothing to apply, the window can read without lining up behind the writer.
            let pending: Bool? = request.interactive ? try? await handle.file.readers.read { snapshot throws(StoreFailure) in
                try !snapshot.query(SearchWiringSQL.hasPendingOutbox, SearchMetaKey.appliedCommit.rawValue).isEmpty
            }.value : true
            if pending != false { await handle.catchUp() }
        }
        let file = handle.file
        let cursor: EngineCursor?
        if let after = request.after {
            guard after.engine == .searchFile, after.snapshot.file == file.identity.salt.bytes, let decoded = WiredCursor.decode(after.token) else {
                throw .cursorExpired
            }
            cursor = decoded
        } else {
            cursor = nil
        }
        let now = engines.now()
        let analyzer = engines.analyzer
        let me = parts.user
        let outcome: Result<WiredRead, WiredFailure>
        do throws(StoreFailure) {
            outcome = try await file.readers.read { snapshot throws(StoreFailure) -> Result<WiredRead, WiredFailure> in
                let with = try StoredWithResolution.read(for: request.query, file: snapshot, in: snapshot)
                let query: EngineQuery
                do throws(SearchQueryGap) {
                    query = try EngineQueryBuilder(analyzer: analyzer, with: with).query(
                        request.query, sort: request.sort, scope: request.scope, visible: WiredScope.visibleSet(request.visible), account: me)
                } catch {
                    return .failure(.gap(error))
                }
                let mentions = query.mentionsMe ? try WiredMentions(account: me, in: snapshot) : nil
                let reader = SearchFileReader(clock: WiredClock(now: now), words: analyzer, mentions: mentions, cancelled: { Task.isCancelled })
                let use = try UseFacts.read(me: me, at: now, in: snapshot)
                let page: RankedPage
                do throws(SearchReaderFailure) {
                    page = try reader.page(EngineRequest(query: query, cursor: cursor, pageSize: request.pageSize), use: use, store: snapshot, authority: snapshot)
                } catch {
                    return .failure(.reader(error))
                }
                let state = try WiredMoveState.read(salt: file.identity.salt, in: snapshot)
                let indexed = if state.begun && !state.moved {
                    try snapshot.query(SearchWiringSQL.recordCount, NoBindings()).first ?? 0
                } else { Int64(0) }
                let coverage = try SearchCoverageReading.report(
                    of: request.scope, visible: request.visible, preparing: state.preparing(indexed: Int(indexed)), in: snapshot)
                return .success(WiredRead(page: page, coverage: coverage))
            }.value
        } catch {
            if case .io(let code) = error, code == SearchMoveRun.damagedPageCode {
                await WiredDamage.replace(handle, seen: file.identity)
                throw .indexDamaged
            }
            throw .store(error)
        }
        switch outcome {
        case .success(let read):
            let moment = MessagePageMoment(file: file.identity.salt.bytes, mark: 0)
            return .page(WiredAnswer.answer(read.page, coverage: read.coverage, sort: request.sort, moment: moment))
        case .failure(.gap(let gap)):
            throw .unsupported(WiredAnswer.unsupported(gap))
        case .failure(.reader(.cancelled)):
            return .superseded
        case .failure(.reader(.searchFileDamaged)):
            await WiredDamage.replace(handle, seen: file.identity)
            throw .indexDamaged
        case .failure(.reader(.store(let failure))):
            throw .store(failure)
        case .failure(.reader(.notBuilt)):
            // An unavailable reader operation cannot answer this page.
            throw .unsupported(.nothingToMatch)
        }
    }

    /// The counts of `request`'s matches, per conversation and per sender, and the total up to 1,000.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? {
        guard let handle = await parts.searchFile() else {
            return nil
        }
        if !request.interactive { await handle.catchUp() }
        let file = handle.file
        let now = engines.now()
        let me = parts.user
        let analyzer = engines.analyzer
        let outcome: Result<MessagePageCounts, WiredFailure>
        do throws(StoreFailure) {
            outcome = try await file.readers.read { snapshot throws(StoreFailure) -> Result<MessagePageCounts, WiredFailure> in
                let with = try StoredWithResolution.read(for: request.query, file: snapshot, in: snapshot)
                let query: EngineQuery
                do throws(SearchQueryGap) {
                    query = try EngineQueryBuilder(analyzer: analyzer, with: with).query(
                        request.query, sort: request.sort, scope: request.scope, visible: WiredScope.visibleSet(request.visible), account: me)
                } catch {
                    return .failure(.gap(error))
                }
                let mentions = query.mentionsMe ? try WiredMentions(account: me, in: snapshot) : nil
                let reader = SearchFileReader(clock: WiredClock(now: now), words: analyzer, mentions: mentions, cancelled: { Task.isCancelled })
                do throws(SearchReaderFailure) {
                    let total = try reader.total(query, upTo: WiredAnswer.countCap, store: snapshot)
                    if request.interactive {
                        return .success(MessagePageCounts(conversations: [:], senders: [:], total: total.count, exact: total.exact))
                    }
                    let counts = try reader.counts(query, store: snapshot)
                    return .success(WiredAnswer.counts(counts, total: total))
                } catch {
                    return .failure(.reader(error))
                }
            }.value
        } catch {
            if case .io(let code) = error, code == SearchMoveRun.damagedPageCode {
                await WiredDamage.replace(handle, seen: file.identity)
                throw .indexDamaged
            }
            throw .store(error)
        }
        switch outcome {
        case .success(let counts): return counts
        case .failure(.gap(let gap)): throw .unsupported(WiredAnswer.unsupported(gap))
        case .failure(.reader(.searchFileDamaged)):
            await WiredDamage.replace(handle, seen: file.identity)
            throw .indexDamaged
        case .failure(.reader(.store(let failure))): throw .store(failure)
        case .failure(.reader(.cancelled)), .failure(.reader(.notBuilt)): return nil
        }
    }
}

/// What one snapshot read for a page.
struct WiredRead: Sendable {
    /// The reader's page.
    let page: RankedPage
    /// The coverage the store states for the page's scope.
    let coverage: SearchCoverageReport
}

/// Why a snapshot's read gave no page, apart from the store failing.
enum WiredFailure: Error, Sendable {
    /// The query has a clause the index cannot take.
    case gap(SearchQueryGap)
    /// The reader failed.
    case reader(SearchReaderFailure)
}

/// The reader's ranking clock over this Mac's clock: the first page's ages count from `now`.
struct WiredClock: SearchReceiveClock {
    /// Milliseconds since 1970.
    let now: Int64

    /// `now`.
    func receiveLimit() -> ServerInstant {
        ServerInstant(milliseconds: now)
    }
}

/// A damaged search file: replaced once through the owner's handle, which every holder of the file shares, so the
/// writer, the move and the reader meeting the same damage replace it once (Search C's `SearchFileHandle.replace`).
enum WiredDamage {
    /// Replaces the file `seen` named; a failure to replace is left to the next query, which meets the damage again.
    static func replace(_ handle: SearchFileHandle, seen: SearchFileIdentity) async {
        _ = try? await handle.replace(seen, because: .damaged)
    }
}
