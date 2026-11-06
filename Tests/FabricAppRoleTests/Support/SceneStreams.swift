import FabricCore
import FabricTestTime
import Testing

/// The composition's own loops and streams as a test drives them by hand (a call intake, a feed relay, a registry's
/// updates): each runs as a tracked task of the scene's clock, so between events it parks at the tracked waits it waits
/// on, and a test waits for what it does by settling the scene. A loop that never does what the test waits for leaves
/// the scene at rest, and the wait fails there instead of at the runner's watchdog.
extension AppScene {
    /// Runs `operation` (a component's run loop a test starts itself) as a tracked task of the scene's clock named
    /// `label`; the test cancels the task when it is done with the component.
    func start(_ label: String, _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        time.activity.root(label, operation: operation)
    }

    /// Records every element `stream` delivers from now on, by a tracked task of the scene's clock that parks at the
    /// stream between elements.
    func record<Element: Sendable>(_ stream: TrackedStream<Element>, label: String = "test.recording") -> SceneRecording<Element> {
        let recording = SceneRecording<Element>()
        let follow: @MainActor () async -> Void = { [weak recording] in
            for await element in stream {
                recording?.append(element)
            }
        }
        recording.follow(with: time.activity.root(label, operation: follow))
        return recording
    }

    /// Starts `operation` (a call into the composition that waits for something the test does next, such as a quit
    /// waiting for its sheet's answer) as a tracked task of the scene's clock named `label`; `result(of:)` settles until it
    /// returned.
    func begin<Value: Sendable>(_ label: String, _ operation: @escaping @MainActor () async -> Value) -> SceneOperation<Value> {
        let pending = SceneOperation<Value>()
        let running: @MainActor () async -> Void = { [weak pending] in
            let value = await operation()
            pending?.value = value
        }
        pending.task = time.activity.root(label, operation: running)
        return pending
    }

    /// The value of `operation`, settling the scene until it returned; nil, with the issue recorded and the operation
    /// cancelled, when the scene comes to rest first.
    func result<Value: Sendable>(of operation: SceneOperation<Value>, sourceLocation: SourceLocation = #_sourceLocation) async -> Value? {
        await settle(until: { operation.value != nil }, sourceLocation: sourceLocation)
        if operation.value == nil {
            operation.task?.cancel()
        }
        return operation.value
    }

    /// The element `index` (from 0) of `recording`, settling the scene until it was recorded; nil, with the issue
    /// recorded, when the scene comes to rest first.
    func element<Element: Sendable>(
        _ index: Int, of recording: SceneRecording<Element>, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Element? {
        await settle(until: { recording.elements.count > index }, sourceLocation: sourceLocation)
        return recording.elements.indices.contains(index) ? recording.elements[index] : nil
    }
}

/// The elements a stream delivered to a test, in order, recorded by a tracked task of a scene (`AppScene.record(_:)`).
@MainActor
final class SceneRecording<Element: Sendable> {
    /// The elements so far.
    private(set) var elements: [Element] = []
    /// The recording task, until `stop()`.
    private var follower: Task<Void, Never>?

    /// Nothing recorded yet.
    init() {}

    /// Adds `element`.
    fileprivate func append(_ element: Element) {
        elements.append(element)
    }

    /// Keeps the task that records.
    fileprivate func follow(with task: Task<Void, Never>) {
        follower = task
    }

    /// Stops recording.
    func stop() {
        follower?.cancel()
        follower = nil
    }
}

/// An operation a scene runs for a test while the test goes on (`AppScene.begin(_:_:)`), and its value once it returned.
@MainActor
final class SceneOperation<Value: Sendable> {
    /// The value; none until the operation returned.
    fileprivate(set) var value: Value?
    /// The task running the operation.
    fileprivate var task: Task<Void, Never>?

    /// Not started yet.
    fileprivate init() {}

    /// Cancels the operation's task, as the user leaving a wait the operation makes (a form closed while its request is
    /// held): the operation answers as its cancellation makes it, and `AppScene.result(of:)` reads that answer.
    func cancel() {
        task?.cancel()
    }
}
