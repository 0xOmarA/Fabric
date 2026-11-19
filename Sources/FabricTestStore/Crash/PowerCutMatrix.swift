internal import FabricCore
package import FabricSQLite
package import FabricTestScratch
package import Foundation
internal import Synchronization

/// An operation a power-cut matrix cuts at every I/O call, and how a successor reads what the medium kept
/// (docs/TESTING.md "Crash injection", DC 20.3, CR-W13-44).
///
/// The operation runs its steps through `PowerCutSteps` on injected clocks and starts no free loops, so the SQLite
/// calls it makes (writes, truncates, syncs, deletes, counted by the test VFS) are the same on every run.
package protocol PowerCutScenario: Sendable {
    /// One step of the operation: an open, a commit, a checkpoint, an import.
    associatedtype Step: Sendable & Hashable
    /// What a successor reads from a power-cut image, for the oracle.
    associatedtype Reading: Sendable & Hashable
    /// Why seeding or the operation failed.
    associatedtype Failure: Error

    /// The operation's steps, in the order `operate` performs them.
    var steps: [Step] { get }

    /// Builds the state before the operation in the empty folder `root`, once per matrix, closing everything it
    /// opened before it returns. Its I/O is not cut: it happens before the world exists.
    func seed(_ root: URL) async throws(Failure)

    /// The operation under test on a copy of the seed whose files join a test VFS world: performs every step
    /// through `steps.perform`, in order, keeping what it opened alive until `perform` returns.
    func operate(_ root: URL, steps: PowerCutSteps<Step>) async throws(Failure)

    /// What the next process finds in the image `image` of the root after a power cut: it opens the files as
    /// production does and reads them. A refusal is a reading too, so this never throws.
    func read(_ image: URL) async -> Reading

    /// Writes into the fresh image folder `image`, at the cut's instant (on the cutting thread, under the world's lock),
    /// the state outside SQLite that survives a power cut and that `read` needs, such as a Keychain double's items. It
    /// must not touch the world's files. By default nothing.
    func captureOutside(into image: URL)

    /// The path of a file relative to the root as the matrix compares the two runs' calls: a scenario whose files
    /// carry a name the operation draws at random (a new account's folder) maps it to a fixed one. By default the
    /// path itself.
    func comparablePath(_ relative: String) -> String

    /// Whether the syncs, truncates and deletes of the file at `relative` (to the root) are cut around. A scenario
    /// whose operation builds a file another matrix already cuts (a store created under `.creating` and renamed into
    /// place, `PowerLossMatrixTests`) leaves its calls out. By default every file's are.
    func cutsAround(_ relative: String) -> Bool
}

extension PowerCutScenario {
    /// Nothing outside SQLite to capture.
    package func captureOutside(into image: URL) {}

    /// The path as it is.
    package func comparablePath(_ relative: String) -> String {
        relative
    }

    /// Every file's calls are cut around.
    package func cutsAround(_ relative: String) -> Bool {
        true
    }
}

/// Cuts the power at every instant an operation changes what its files hold durably, under each power-loss model,
/// and judges what a successor reads from each image (DC 20.3, CR-W13-44).
///
/// The scenario's root is seeded once. A dry run of the operation on a copy of the seed, in a test VFS world tracking
/// unsynced writes, lists its calls (`SQLiteIOOrdinal` 1 to n) and the call count after each step. The cuts are just
/// before and just after every sync, truncate and delete, just before each step's first call, and after call n (the
/// writes in between are not cut one by one: the cut before the next sync holds them all unsynced, and the subset
/// and torn models leave every subset and prefix of them on the medium, with the same steps returned). A second run
/// on a fresh copy must make the same calls; at each cut it stops the world under its lock without killing it
/// (`SQLiteTestWorld.observe`, `snapshot`) and builds one image per model the caller picks for that cut
/// (`PowerLossModel`: every unsynced write lost, a seeded subset lost, a torn sector), which is exactly what a kill
/// there followed by a power cut leaves; models with the same outcome at a cut share one image. The successor reads
/// each image, a few side by side; images with equal bytes are read once.
///
/// The report's findings are empty when the matrix holds. It finds: a run that failed; runs whose calls differ (the
/// cuts would not mean anything); a cut that never fired; and every violation the oracle names.
///
/// ```swift
/// let report = try await PowerCutMatrix.run(scenario: ThreeCommits(), models: { _ in [.allUnsyncedWritesLost] }) { cut, labels in
///     labels.count >= cut.returned.count ? [] : ["lost a returned commit: \(labels)"]
/// }
/// #expect(report.findings == [])
/// ```
package enum PowerCutMatrix {
    /// Runs the matrix of `scenario` in a new folder of the test's scratch scope, building the images `models` names
    /// for each cut and judging every reading with `oracle`, which returns the violations it sees.
    package static func run<Scenario: PowerCutScenario>(
        scenario: Scenario, models: @escaping @Sendable (PowerCutPoint) -> [PowerLossModel],
        oracle: @escaping @Sendable (PowerCutCase<Scenario.Step>, Scenario.Reading) -> [String]
    ) async throws(PowerCutMatrixFailure<Scenario.Failure>) -> PowerCutReport<Scenario.Step> {
        let folders = try await PowerCutFolders<Scenario.Failure>.seeded(by: scenario)
        let dry = try await operation(scenario, in: folders, imaging: [:])
        if let failure = dry.failure {
            return .failed([.runFailed(failure)], calls: dry.calls.count)
        }
        guard dry.callsAfterStep.count == scenario.steps.count else {
            return .failed(
                [.stepsNotPerformed(expected: scenario.steps.count, performed: dry.callsAfterStep.count)],
                calls: dry.calls.count)
        }
        let points = dry.calls.cutPoints(callsAfterStep: dry.callsAfterStep) { scenario.cutsAround($0) }
        let imaging = Dictionary(uniqueKeysWithValues: points.map { point in (point, models(point)) })
        let imaged = try await operation(scenario, in: folders, imaging: imaging)
        var findings: [PowerCutFinding] = []
        if let failure = imaged.failure {
            findings.append(.runFailed(failure))
        }
        if let difference = PowerCutCalls.firstDifference(dry.calls, imaged.calls) {
            findings.append(.runsDiffer(atCall: difference))
        }
        guard findings.isEmpty else {
            return .failed(findings, calls: dry.calls.count)
        }

        let progressMap = PowerCutProgressMap(steps: scenario.steps, callsAfterStep: dry.callsAfterStep)
        var judged: [PowerCutJudgedImage] = []
        var distinct: [Data: Int] = [:]
        var toRead: [URL] = []
        var byFolder: [URL: Int] = [:]
        for point in points {
            let images = imaged.images[point] ?? []
            guard !images.isEmpty else {
                findings.append(.cutMissed(point))
                continue
            }
            for image in images {
                let reading: Int
                if let known = byFolder[image.folder] {
                    reading = known
                } else {
                    let contents = try folders.contents(of: image.folder)
                    if let known = distinct[contents] {
                        reading = known
                    } else {
                        reading = toRead.count
                        distinct[contents] = reading
                        toRead.append(image.folder)
                    }
                    byFolder[image.folder] = reading
                }
                judged.append(PowerCutJudgedImage(point: point, model: image.model, reading: reading))
            }
        }
        distinct = [:]
        let readings = await readEach(toRead, by: scenario)
        var cases: [PowerCutCase<Scenario.Step>] = []
        for image in judged {
            let progress = progressMap.at(image.point)
            let cutCase = PowerCutCase(point: image.point, model: image.model, returned: progress.returned, progress: progress.stage)
            cases.append(cutCase)
            findings += oracle(cutCase, readings[image.reading]).map { .oracleViolated(cutCase.description, $0) }
        }
        for folder in byFolder.keys {
            try folders.remove(folder)
        }
        return PowerCutReport(
            calls: dry.calls.count, cuts: points.count, cases: cases, distinctImages: readings.count, findings: findings)
    }

    /// How many images a matrix reads at once: the successor's opens are independent (each image is its own folder),
    /// and reading them side by side keeps a matrix within its unit time on a machine with spare cores.
    private static let concurrentReads = 4

    /// The successor's reading of each folder of `images`, in their order, `concurrentReads` at a time.
    private static func readEach<Scenario: PowerCutScenario>(_ images: [URL], by scenario: Scenario) async -> [Scenario.Reading] {
        let finished = await withTrackedTaskGroup(in: .untracked, of: PowerCutReadImage<Scenario.Reading>.self) { group in
            var finished: [PowerCutReadImage<Scenario.Reading>] = []
            for (index, image) in images.enumerated() {
                if index >= concurrentReads, let done = await group.next() {
                    finished.append(done)
                }
                group.addTask("powerCut.read") { PowerCutReadImage(index: index, reading: await scenario.read(image)) }
            }
            while let done = await group.next() {
                finished.append(done)
            }
            return finished
        }
        return finished.sorted { $0.index < $1.index }.map(\.reading)
    }

    /// One run of the operation on a fresh copy of the seed, imaging the world at each cut of `imaging` under that
    /// cut's models: its calls through its last step, the call count after each step, its images and its failure.
    private static func operation<Scenario: PowerCutScenario>(
        _ scenario: Scenario, in folders: PowerCutFolders<Scenario.Failure>, imaging: [PowerCutPoint: [PowerLossModel]]
    ) async throws(PowerCutMatrixFailure<Scenario.Failure>) -> PowerCutRun {
        let root = try folders.freshRoot()
        let world = try folders.world(at: root)
        let shelf = PowerCutShelf(folder: try folders.imageFolder(), imaging: imaging) { image in scenario.captureOutside(into: image) }
        let ordinals = Set(imaging.keys.compactMap { point -> SQLiteIOOrdinal? in
            if case .beforeCall(let ordinal) = point { ordinal } else { nil }
        })
        world.observe(ordinals) { ordinal, instant in shelf.build(.beforeCall(ordinal), at: instant) }
        let atEnd: @Sendable () -> Void
        switch imaging[.afterLastCall] {
        case .some:
            atEnd = { world.snapshot { (instant: SQLiteWorldInstant) throws(Never) in shelf.build(.afterLastCall, at: instant) } }
        case .none:
            atEnd = {}
        }
        let steps = PowerCutSteps(scenario.steps, world: world, atEnd: atEnd)
        let failure: String?
        do {
            try await scenario.operate(root, steps: steps)
            failure = nil
        } catch {
            failure = String(describing: error)
        }
        world.observe([]) { _, _ in }
        let callsAfterStep = steps.callsAfterStep
        let calls = PowerCutCalls(world.ledger) { scenario.comparablePath($0) }.through(callsAfterStep.last ?? 0)
        try folders.remove(root)
        if let imageFailure = shelf.failure {
            throw .image(imageFailure)
        }
        return PowerCutRun(calls: calls, callsAfterStep: callsAfterStep, images: shelf.images, failure: failure)
    }
}

extension PowerCutReport {
    /// A report of a matrix that stopped before its cuts.
    fileprivate static func failed(_ findings: [PowerCutFinding], calls: Int) -> PowerCutReport {
        PowerCutReport(calls: calls, cuts: 0, cases: [], distinctImages: 0, findings: findings)
    }
}

/// Where a power cut falls in an operation's calls.
package enum PowerCutPoint: Sendable, Hashable, CustomStringConvertible {
    /// Just before this call: every earlier call reached the files, this one and every later one did not.
    case beforeCall(SQLiteIOOrdinal)
    /// After the last call, once every step returned.
    case afterLastCall

    /// The cut as a finding names it.
    package var description: String {
        switch self {
        case .beforeCall(let ordinal): "before call \(ordinal)"
        case .afterLastCall: "after the last call"
        }
    }
}

/// Where the operation stood at a cut.
package enum PowerCutStage<Step: Sendable & Hashable>: Sendable, Hashable {
    /// Inside this step: it had started its calls (or was about to) and had not returned.
    case during(Step)
    /// Every step had returned.
    case finished
}

/// One image the oracle judges: where the power was cut, under which model, and how far the operation had got.
package struct PowerCutCase<Step: Sendable & Hashable>: Sendable, Hashable, CustomStringConvertible {
    /// The cut.
    package let point: PowerCutPoint
    /// What the cut lost of the unsynced writes.
    package let model: PowerLossModel
    /// The steps that had returned before the cut, in order.
    package let returned: [Step]
    /// The step the cut fell in.
    package let progress: PowerCutStage<Step>

    /// The case as a finding names it.
    package var description: String {
        switch progress {
        case .during(let step): "cut \(point) during \(step) under \(model)"
        case .finished: "cut \(point) under \(model)"
        }
    }
}

/// What a power-cut matrix ran and found.
package struct PowerCutReport<Step: Sendable & Hashable>: Sendable {
    /// The I/O calls of the operation's dry run.
    package let calls: Int
    /// The cuts the matrix made.
    package let cuts: Int
    /// Every image the oracle judged.
    package let cases: [PowerCutCase<Step>]
    /// How many images held different bytes (each was read once).
    package let distinctImages: Int
    /// Everything that makes the matrix fail; empty when it holds.
    package let findings: [PowerCutFinding]
}

/// Something that makes a power-cut matrix fail.
package enum PowerCutFinding: Sendable, Hashable, CustomStringConvertible {
    /// A run of the operation threw (described).
    case runFailed(String)
    /// The dry run and the imaging run made different calls from this call on: the operation is not deterministic,
    /// so the images would not belong to the cuts.
    case runsDiffer(atCall: Int)
    /// The operation did not perform every declared step through `PowerCutSteps`.
    case stepsNotPerformed(expected: Int, performed: Int)
    /// The cut never fired: the imaging run ended before reaching it.
    case cutMissed(PowerCutPoint)
    /// The oracle saw a violation in the reading of the case (named).
    case oracleViolated(String, String)

    /// The finding as a test failure prints it.
    package var description: String {
        switch self {
        case .runFailed(let failure): "a run of the operation failed: \(failure)"
        case .runsDiffer(let call): "the runs differ from call #\(call)"
        case .stepsNotPerformed(let expected, let performed): "\(performed) of \(expected) steps were performed"
        case .cutMissed(let point): "the cut \(point) never fired"
        case .oracleViolated(let cutCase, let violation): "\(cutCase): \(violation)"
        }
    }
}

/// Why a power-cut matrix could not run at all.
package enum PowerCutMatrixFailure<ScenarioFailure: Error>: Error {
    /// The test's scratch folder could not be claimed.
    case scratch(ScratchFailure)
    /// The scenario's seeding failed.
    case seed(ScenarioFailure)
    /// The test VFS could not be installed.
    case storage(SQLiteFailure)
    /// Building a power-cut image failed.
    case image(PowerLossFailure)
    /// Copying, reading or deleting a folder of the matrix failed.
    case fileSystem(path: String, reason: String)
}

/// The operation's steps as one run performs them, recording the world's call count after each.
///
/// ```swift
/// try await steps.perform { step throws(StoreFailure) in
///     switch step {
///     case .commit(let label): try await writer.insertProbe(label: label)
///     }
/// }
/// ```
package final class PowerCutSteps<Step: Sendable & Hashable>: Sendable {
    /// The steps, in order.
    package let steps: [Step]
    /// The world of the run.
    private let world: SQLiteTestWorld
    /// What runs once every step returned: the cut after the last call.
    private let atEnd: @Sendable () -> Void
    /// The world's call count after each step so far.
    private let counts = Mutex<[Int]>([])

    /// The steps of one run in `world`.
    init(_ steps: [Step], world: SQLiteTestWorld, atEnd: @escaping @Sendable () -> Void) {
        self.steps = steps
        self.world = world
        self.atEnd = atEnd
    }

    /// Performs every step with `body`, in order, then the run's end (the cut after the last call, when that is the
    /// cut). Returns early with the error of the step that threw.
    package func perform<Failure: Error>(_ body: (Step) async throws(Failure) -> Void) async throws(Failure) {
        for step in steps {
            try await body(step)
            let calls = world.ledger.lastOrdinal?.value ?? 0
            counts.withLock { $0.append(calls) }
        }
        atEnd()
    }

    /// The world's call count after each step that returned.
    var callsAfterStep: [Int] {
        counts.withLock { $0 }
    }
}

/// Which steps had returned at each cut, from the dry run's call counts.
private struct PowerCutProgressMap<Step: Sendable & Hashable> {
    /// The steps.
    let steps: [Step]
    /// The call count after each step.
    let callsAfterStep: [Int]

    /// How far the operation had got at `point`: a cut before call k falls in the first step whose calls reach k.
    func at(_ point: PowerCutPoint) -> PowerCutProgress<Step> {
        guard case .beforeCall(let ordinal) = point,
            let index = callsAfterStep.firstIndex(where: { $0 >= ordinal.value })
        else {
            return PowerCutProgress(returned: steps, stage: .finished)
        }
        return PowerCutProgress(returned: Array(steps.prefix(index)), stage: .during(steps[index]))
    }
}

/// The steps that returned before a cut and the step it fell in.
private struct PowerCutProgress<Step: Sendable & Hashable> {
    /// The returned steps.
    let returned: [Step]
    /// The step the cut fell in.
    let stage: PowerCutStage<Step>
}

/// One call as two runs must both make it: which file, which role, which operation (outcomes aside, since a cut
/// drops the calls from the cut on).
private struct PowerCutCall: Hashable {
    /// The call's ordinal.
    let ordinal: Int
    /// The file, relative to the world's root.
    let file: String
    /// The file's role.
    let role: SQLiteFileRole
    /// The operation.
    let operation: SQLiteIOOperation
}

/// The calls of one run, in order.
private struct PowerCutCalls {
    /// The calls (a directory sync shares its call's ordinal).
    let events: [PowerCutCall]

    /// The calls of `ledger`, each file named as `paths` maps it.
    init(_ ledger: SQLiteSyncLedger, paths: (String) -> String) {
        events = ledger.events.map { event in
            PowerCutCall(ordinal: event.ordinal.value, file: paths(event.file), role: event.role, operation: event.operation)
        }
    }

    /// The calls before `point`.
    private init(events: [PowerCutCall]) {
        self.events = events
    }

    /// How many calls the run made.
    var count: Int {
        events.last?.ordinal ?? 0
    }

    /// The cuts of a matrix over these calls: just before and just after every sync, truncate and delete (the
    /// instants a file's durable state changes) of every file `files` admits, just before the first call of each
    /// step (between two steps, where the previous one has returned), and after the last call. The writes between
    /// two such instants are not cut one by one: a cut before the next sync holds all of them unsynced, and the
    /// seeded-subset and torn models leave every subset and prefix of them on the medium, while the steps that had
    /// returned are the same. A folder's sync shares the ordinal of the file call that made it, so the file decides.
    func cutPoints(callsAfterStep: [Int], around files: (String) -> Bool) -> [PowerCutPoint] {
        let total = count
        var ordinals = Set<Int>()
        for event in events where event.role != .directory && files(event.file) {
            switch event.operation {
            case .sync, .truncate, .delete, .rename:
                ordinals.insert(event.ordinal)
                ordinals.insert(event.ordinal + 1)
            case .write:
                break
            }
        }
        for (index, after) in callsAfterStep.enumerated() {
            let before = index == 0 ? 0 : callsAfterStep[index - 1]
            if after > before {
                ordinals.insert(before + 1)
            }
        }
        let inside = ordinals.filter { $0 >= 1 && $0 <= total }.sorted().compactMap(SQLiteIOOrdinal.init)
        return inside.map(PowerCutPoint.beforeCall) + [.afterLastCall]
    }

    /// The calls up to and including call `last`: a dry run's calls once its last step returned, without the ones
    /// closing its files afterwards make (no cut falls there).
    func through(_ last: Int) -> PowerCutCalls {
        PowerCutCalls(events: events.filter { $0.ordinal <= last })
    }

    /// The ordinal of the first call where `first` and `second` differ, `nil` when they are equal.
    static func firstDifference(_ first: PowerCutCalls, _ second: PowerCutCalls) -> Int? {
        for (left, right) in zip(first.events, second.events) where left != right {
            return left.ordinal
        }
        guard first.events.count != second.events.count else {
            return nil
        }
        let longer = first.events.count > second.events.count ? first.events : second.events
        return longer[min(first.events.count, second.events.count)].ordinal
    }
}

/// What one run of the operation left.
private struct PowerCutRun {
    /// Its calls through its last step.
    let calls: PowerCutCalls
    /// The call count after each step that returned.
    let callsAfterStep: [Int]
    /// The images built at each cut.
    let images: [PowerCutPoint: [PowerCutImage]]
    /// Why it failed, when it did.
    let failure: String?
}

/// One image the oracle judges, in the order of the cuts: its cut, its model and which distinct reading is its.
private struct PowerCutJudgedImage {
    /// The cut.
    let point: PowerCutPoint
    /// The model the image was built under.
    let model: PowerLossModel
    /// The position of its reading among the distinct images read.
    let reading: Int
}

/// The successor's reading of one distinct image, with the image's position among them.
private struct PowerCutReadImage<Reading: Sendable>: Sendable {
    /// The image's position among the distinct images.
    let index: Int
    /// What the successor read.
    let reading: Reading
}

/// One image built at a cut.
private struct PowerCutImage: Sendable {
    /// The model it was built under.
    let model: PowerLossModel
    /// The folder holding it, a copy of the root.
    let folder: URL
}

/// Where the world's observer, which runs on the observed call's thread under the world's lock, builds and leaves
/// the images of each cut.
private final class PowerCutShelf: Sendable {
    /// The folder the images go into.
    private let folder: URL
    /// The models of each cut.
    private let imaging: [PowerCutPoint: [PowerLossModel]]
    /// Writes the state outside SQLite into an image.
    private let outside: @Sendable (URL) -> Void
    /// The images built so far, and the first failure.
    private let state = Mutex(PowerCutShelfState())

    /// A shelf building, at each cut of `imaging`, one image per model in `folder`, each completed by `outside`.
    init(folder: URL, imaging: [PowerCutPoint: [PowerLossModel]], outside: @escaping @Sendable (URL) -> Void) {
        self.folder = folder
        self.imaging = imaging
        self.outside = outside
    }

    /// Builds the images of `point` from the world at `instant`: one per distinct outcome of its models (models that
    /// lose the same unsynced changes share an image).
    func build(_ point: PowerCutPoint, at instant: SQLiteWorldInstant) {
        let number = state.withLock { state in
            state.cuts += 1
            return state.cuts
        }
        var images: [PowerCutImage] = []
        var built: [PowerLossOutcome: URL] = [:]
        for (index, model) in (imaging[point] ?? []).enumerated() {
            let outcome = instant.outcome(of: model)
            if let same = built[outcome] {
                images.append(PowerCutImage(model: model, folder: same))
                continue
            }
            let image = folder.appending(path: "cut-\(number)-\(index)", directoryHint: .isDirectory)
            built[outcome] = image
            do throws(PowerLossFailure) {
                try instant.image(model, into: image)
                outside(image)
            } catch {
                state.withLock { state in
                    if state.failure == nil {
                        state.failure = error
                    }
                }
                return
            }
            images.append(PowerCutImage(model: model, folder: image))
        }
        state.withLock { $0.images[point] = images }
    }

    /// The images of each cut that fired.
    var images: [PowerCutPoint: [PowerCutImage]] {
        state.withLock { $0.images }
    }

    /// The first failure to build an image, when one failed.
    var failure: PowerLossFailure? {
        state.withLock { $0.failure }
    }
}

/// What a shelf holds.
private struct PowerCutShelfState: Sendable {
    /// The cuts imaged so far, which numbers their folders.
    var cuts = 0
    /// The images of each cut.
    var images: [PowerCutPoint: [PowerCutImage]] = [:]
    /// The first failure.
    var failure: PowerLossFailure?
}

/// The folders of one matrix: the seed, the copies the runs operate on and the images.
private final class PowerCutFolders<Failure: Error>: Sendable {
    /// The matrix's folder.
    let folder: URL
    /// The seeded state, never opened after seeding.
    let seed: URL
    /// The runs made so far, which names the next copy.
    private let runs = Mutex(0)

    /// The folders under `folder`, with the seed at `seed`.
    private init(folder: URL, seed: URL) {
        self.folder = folder
        self.seed = seed
    }

    /// A matrix folder seeded by `scenario`.
    static func seeded<Scenario: PowerCutScenario>(by scenario: Scenario) async throws(PowerCutMatrixFailure<Failure>)
        -> PowerCutFolders where Scenario.Failure == Failure
    {
        let folder: URL
        do {
            folder = try TestScratch.newFolder(named: "power-cut")
        } catch {
            throw .scratch(error)
        }
        let folders = PowerCutFolders(folder: folder, seed: folder.appending(path: "seed", directoryHint: .isDirectory))
        try folders.fileSystem(folders.seed) {
            try FileManager.default.createDirectory(at: folders.seed, withIntermediateDirectories: false)
        }
        do {
            try await scenario.seed(folders.seed)
        } catch {
            throw .seed(error)
        }
        return folders
    }

    /// A fresh copy of the seed for one run, without `-shm` and `.lock` files, as a process opening the seed after
    /// its seeding process ended would find it.
    func freshRoot() throws(PowerCutMatrixFailure<Failure>) -> URL {
        let number = runs.withLock { count in
            count += 1
            return count
        }
        let root = folder.appending(path: "run-\(number)", directoryHint: .isDirectory)
        let manager = FileManager.default
        try fileSystem(root) {
            try manager.copyItem(at: seed, to: root)
            if let walker = manager.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let file as URL in walker
                where file.pathExtension == "lock" || file.lastPathComponent.hasSuffix("-shm") {
                    try manager.removeItem(at: file)
                }
            }
        }
        return root
    }

    /// An empty folder the images of one cut go into (each image is a folder inside it that must not exist yet).
    func imageFolder() throws(PowerCutMatrixFailure<Failure>) -> URL {
        let number = runs.withLock { $0 }
        let images = folder.appending(path: "images-\(number)", directoryHint: .isDirectory)
        try fileSystem(images) { try FileManager.default.createDirectory(at: images, withIntermediateDirectories: false) }
        return images
    }

    /// A world over `root` keeping the pre-images a power cut needs.
    func world(at root: URL) throws(PowerCutMatrixFailure<Failure>) -> SQLiteTestWorld {
        do {
            return try SQLiteTestVFS.installAsDefault().world(at: root, tracking: .unsyncedWrites)
        } catch {
            throw .storage(error)
        }
    }

    /// Every file under `image`, path, length and bytes, in path order: images with equal contents read the same.
    /// The images are a few small database files, so their bytes themselves are the key.
    func contents(of image: URL) throws(PowerCutMatrixFailure<Failure>) -> Data {
        var contents = Data()
        let manager = FileManager.default
        let prefix = image.standardizedFileURL.path(percentEncoded: false).count
        var files: [URL] = []
        if let walker = manager.enumerator(at: image, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in walker where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(file)
            }
        }
        for file in files.sorted(by: { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }) {
            let relative = String(file.standardizedFileURL.path(percentEncoded: false).dropFirst(prefix))
            let bytes: Data
            do {
                bytes = try Data(contentsOf: file)
            } catch {
                throw .fileSystem(path: file.path(percentEncoded: false), reason: String(describing: error))
            }
            contents.append(Data("\(relative)\n\(bytes.count)\n".utf8))
            contents.append(bytes)
        }
        return contents
    }

    /// Deletes `item`, which the matrix no longer needs.
    func remove(_ item: URL) throws(PowerCutMatrixFailure<Failure>) {
        try fileSystem(item) {
            if FileManager.default.fileExists(atPath: item.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: item)
            }
        }
    }

    /// Runs a file-system step, reporting a failure with `path`.
    private func fileSystem(_ path: URL, _ step: () throws -> Void) throws(PowerCutMatrixFailure<Failure>) {
        do {
            try step()
        } catch {
            throw .fileSystem(path: path.path(percentEncoded: false), reason: String(describing: error))
        }
    }
}
