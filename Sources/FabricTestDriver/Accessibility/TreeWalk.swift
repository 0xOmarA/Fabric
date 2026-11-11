/// An element of a tree the driver walks: something whose children can be read, one read per element.
///
/// `AXNode` is the one conformance the driver uses; the abstraction exists so the walk's deadline handling can be
/// tested against a tree whose reads are slow on purpose, which no real application offers on demand.
protocol TreeNode {
    /// The element's children, read now.
    var children: [Self] { get }
}

/// An element of a tree that shows texts of its own, which `allTexts(maxDepth:within:)` and `shows(_:within:)` search.
protocol TextNode: TreeNode {
    /// The texts this element itself shows or announces, without empty ones.
    var ownTexts: [String] { get }
}

/// A lazy breadth-first walk below an element, bounded by depth, by count and by a deadline.
///
/// Nothing is read before the walk is iterated: an element's children are read only once every element found so far has
/// been handed out, so a search that stops early (`first(where:)`, `contains(where:)`) never reads the rest of the
/// tree. The deadline is checked before every element is handed out and before every read of children, so a search
/// iterating the walk ends at the deadline and runs its predicate at most once after it. That bound holds only for
/// searches over the walk itself: an array copied out of it carries no deadline, so callers search the walk directly
/// and keep from each element, in the same pass, whatever a later step needs.
struct TreeWalk<Node: TreeNode>: Sequence {
    /// The element the walk starts from.
    let root: Node
    /// Whether `root` itself is handed out before its descendants.
    let rootInclusion: RootInclusion
    /// The deepest level handed out; the root's children are level 1.
    let maxDepth: Int
    /// How many elements are handed out at most.
    let limit: Int
    /// The instant after which the walk hands out nothing more.
    let deadline: Deadline

    /// Whether the walk hands out no element at all (nothing below the root, or the deadline has passed).
    var isEmpty: Bool {
        var iterator = makeIterator()
        return iterator.next() == nil
    }

    /// A fresh iteration from the root.
    func makeIterator() -> Iterator {
        Iterator(walk: self)
    }

    /// One iteration of a `TreeWalk`.
    struct Iterator: IteratorProtocol {
        /// The deadline of the walk.
        private let deadline: Deadline
        /// The deepest level handed out.
        private let maxDepth: Int
        /// How many elements may still be handed out.
        private var remaining: Int
        /// Elements found but not handed out yet, in breadth-first order.
        private var unvisited: ArraySlice<Placed>
        /// Elements handed out (or the excluded root) whose children have not been read yet, in breadth-first order.
        private var unexpanded: ArraySlice<Placed>

        /// Starts an iteration of `walk`.
        init(walk: TreeWalk) {
            deadline = walk.deadline
            maxDepth = walk.maxDepth
            remaining = walk.limit
            let root = Placed(node: walk.root, depth: 0)
            switch walk.rootInclusion {
            case .included:
                unvisited = [root]
                unexpanded = []
            case .excluded:
                unvisited = []
                unexpanded = [root]
            }
        }

        /// The next element, reading the children of earlier ones only when every element found so far has been handed
        /// out; nothing once the limit is reached or the deadline has passed.
        mutating func next() -> Node? {
            guard remaining > 0 else {
                return nil
            }
            while unvisited.isEmpty {
                guard !deadline.hasPassed, let parent = unexpanded.popFirst() else {
                    return nil
                }
                unvisited.append(contentsOf: parent.node.children.map { Placed(node: $0, depth: parent.depth + 1) })
            }
            guard !deadline.hasPassed, let next = unvisited.popFirst() else {
                return nil
            }
            remaining -= 1
            if next.depth < maxDepth {
                unexpanded.append(next)
            }
            return next.node
        }
    }

    /// An element with its level below the root.
    private struct Placed {
        /// The element.
        let node: Node
        /// Its level: 0 for the root, 1 for its children.
        let depth: Int
    }
}

/// Whether a walk hands out the element it starts from.
enum RootInclusion {
    /// The root comes first, then its descendants (the texts an element and everything inside it show).
    case included
    /// Only the descendants (the elements inside a window or a row).
    case excluded
}

/// A deadline over any list the driver reads from another application.
extension Sequence {
    /// The elements handed out while `deadline` has not passed, lazily, so a search over a list of elements (the
    /// candidates a walk found, a process's windows) stops reading their attributes at the deadline.
    func until(_ deadline: Deadline) -> LazyPrefixWhileSequence<Self> {
        lazy.prefix { _ in !deadline.hasPassed }
    }
}
