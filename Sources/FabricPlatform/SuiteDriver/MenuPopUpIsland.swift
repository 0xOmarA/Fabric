package import AppKit

/// FabricPlatform's unsafe island for the in-app driver's catch of a menu built at a press (BB 1.6): a control that
/// builds its menu when it is pressed (an AppKit button whose action makes a menu and pops it up, SwiftUI's `Menu`)
/// hands that menu to AppKit only in the call that shows it, `popUp(positioning:at:in:)` or
/// `popUpContextMenu(_:with:for:)`, which then runs the menu's tracking loop; a test copy that is not frontmost cannot
/// leave that loop. AppKit offers no safe way to be told of the menu before it tracks, so `install` replaces the
/// implementations of those three NSMenu methods with ones that first offer the menu to `MenuBuiltAtPress.offer(_:)` and
/// call AppKit's own when it declines. `inPlace` reads back that the replacements are the methods' implementations, so a
/// test calls a pop-up only once it knows the call returns at once; `implementations` reads the three methods' current
/// implementations and `restore` puts back the ones `install` found, so the gate's tests compare AppKit's own before
/// and after a launch and after each driver command.
///
/// Safety: `install` runs on the main thread, and only from the suite driver's `press-pick` command, which only the
/// socket of a started `SuiteDriverListener` answers (the suite gate: the suite mark, an identifier no person runs, a
/// data root of its own); a person's copy never replaces anything (`MenuBuiltAtPressGateTests`). Each replacement is a
/// block of the method's exact Objective-C signature, and each keeps the implementation it replaced, read before it is
/// replaced and never released, which it calls with the same arguments whenever the catch is not armed or declines, so
/// a menu nobody asked for behaves as before. No pointer is kept past a call; implementations are compared by address.
///
/// What the tests show (`MenuBuiltAtPressGateTests`): a copy without the suite mark gets no driver and the three methods
/// keep their implementations; of every driver command only `press-pick` replaces them, when its request arrives; in the
/// sources only `press-pick` reaches the install; and a menu nobody asked for goes on to the method that was there (over
/// a stand-in, never AppKit's tracking). What is not shown is a whole marked launch with a bound socket: a test cannot
/// bind one (the test scratch paths are longer than a Unix socket address, and tests may not use `/tmp`).
@MainActor
package enum MenuPopUpIsland {
    /// `-[NSMenu popUpMenuPositioningItem:atLocation:inView:]`.
    private typealias PopUp = @convention(c) (NSMenu, Selector, NSMenuItem?, NSPoint, NSView?) -> Bool
    /// `+[NSMenu popUpContextMenu:withEvent:forView:]`.
    private typealias Context = @convention(c) (AnyClass, Selector, NSMenu, NSEvent, NSView?) -> Void
    /// `+[NSMenu popUpContextMenu:withEvent:forView:withFont:]`.
    private typealias ContextFont = @convention(c) (AnyClass, Selector, NSMenu, NSEvent, NSView?, NSFont?) -> Void

    /// One replaced method: where it is, the implementation it had and the one `install` gave it.
    @unsafe private struct Replaced {
        /// The method's selector.
        let name: Selector
        /// Whether it is a class method of NSMenu.
        let isClassMethod: Bool
        /// The implementation it had before `install`, which the replacement calls and `restore` puts back.
        let original: IMP
        /// The implementation `install` gave it.
        let replacement: IMP
    }

    /// The three methods, by selector and whether each is a class method.
    private static let methods: [(name: Selector, isClassMethod: Bool)] = [
        (#selector(NSMenu.popUp(positioning:at:in:)), false),
        (#selector(NSMenu.popUpContextMenu(_:with:for:)), true),
        (NSSelectorFromString("popUpContextMenu:withEvent:forView:withFont:"), true),
    ]

    /// What `install` replaced; empty before it ran and after `restore`.
    private static var replaced: [Replaced] = unsafe []

    /// The method `name` of NSMenu.
    private static func method(_ name: Selector, classMethod: Bool) -> Method? {
        unsafe classMethod ? class_getClassMethod(NSMenu.self, name) : class_getInstanceMethod(NSMenu.self, name)
    }

    /// The addresses of the three methods' current implementations, in `methods`' order (0 for a method NSMenu lacks).
    package static func implementations() -> [Int] {
        methods.map { entry in
            unsafe method(entry.name, classMethod: entry.isClassMethod).map { unsafe Int(bitPattern: method_getImplementation($0)) } ?? 0
        }
    }

    /// Whether each of the three methods has the implementation `install` gave it.
    package static var inPlace: Bool {
        let entries = unsafe replaced
        guard unsafe entries.count == methods.count else { return false }
        return unsafe entries.allSatisfy { entry in
            unsafe method(entry.name, classMethod: entry.isClassMethod).map { unsafe method_getImplementation($0) == entry.replacement } ?? false
        }
    }

    /// Replaces the three methods, once until `restore`. `offer` answers nil when it declines the menu, and otherwise
    /// whether an item of it was chosen, the answer AppKit's pop-up gives; the replaced method is then not called and the
    /// menu never shows.
    static func install(_ offer: @escaping @MainActor (NSMenu) -> Bool?) {
        guard unsafe replaced.isEmpty else { return }
        let popUpName = methods[0].name
        if let method = unsafe method(popUpName, classMethod: false) {
            let original = unsafe method_getImplementation(method)
            let call = unsafe unsafeBitCast(original, to: PopUp.self)
            let replacement: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, item, location, view in
                MainActor.assumeIsolated { offer(menu) } ?? call(menu, popUpName, item, location, view)
            }
            unsafe swap(method, popUpName, isClassMethod: false, original: original, block: replacement)
        }
        let contextName = methods[1].name
        if let method = unsafe method(contextName, classMethod: true) {
            let original = unsafe method_getImplementation(method)
            let call = unsafe unsafeBitCast(original, to: Context.self)
            let replacement: @convention(block) (AnyClass, NSMenu, NSEvent, NSView?) -> Void = { owner, menu, event, view in
                if MainActor.assumeIsolated({ offer(menu) }) == nil {
                    call(owner, contextName, menu, event, view)
                }
            }
            unsafe swap(method, contextName, isClassMethod: true, original: original, block: replacement)
        }
        let fontName = methods[2].name
        if let method = unsafe method(fontName, classMethod: true) {
            let original = unsafe method_getImplementation(method)
            let call = unsafe unsafeBitCast(original, to: ContextFont.self)
            let replacement: @convention(block) (AnyClass, NSMenu, NSEvent, NSView?, NSFont?) -> Void = { owner, menu, event, view, font in
                if MainActor.assumeIsolated({ offer(menu) }) == nil {
                    call(owner, fontName, menu, event, view, font)
                }
            }
            unsafe swap(method, fontName, isClassMethod: true, original: original, block: replacement)
        }
    }

    /// Gives `method` the implementation of `block`, keeping `original` for `restore`.
    private static func swap(_ method: Method, _ name: Selector, isClassMethod: Bool, original: IMP, block: Any) {
        let replacement = unsafe imp_implementationWithBlock(block)
        _ = unsafe method_setImplementation(method, replacement)
        unsafe replaced.append(Replaced(name: name, isClassMethod: isClassMethod, original: original, replacement: replacement))
    }

    /// For the gate's tests: gives `popUp(positioning:at:in:)` the implementation `standIn` (which answers for the
    /// menu, never tracking) in place of AppKit's, runs `body`, in which an `install` lays the replacement over the
    /// stand-in and so forwards to it, then puts AppKit's own back (and removes the replacement). `body` runs only once
    /// the stand-in is read back as the method's implementation, so a pop-up in it never reaches AppKit's tracking;
    /// answers whether it ran.
    package static func withStandIn(_ standIn: @escaping @MainActor (NSMenu) -> Bool, _ body: () -> Void) -> Bool {
        restore()
        let name = methods[0].name
        guard let method = unsafe method(name, classMethod: false) else { return false }
        let appKit = unsafe method_getImplementation(method)
        let block: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, _, _, _ in
            MainActor.assumeIsolated { standIn(menu) }
        }
        let stand = unsafe imp_implementationWithBlock(block)
        _ = unsafe method_setImplementation(method, stand)
        defer {
            restore()
            _ = unsafe method_setImplementation(method, appKit)
        }
        guard unsafe method_getImplementation(method) == stand else { return false }
        body()
        return true
    }

    /// Puts back the implementations `install` found, so the next `install` replaces them again.
    package static func restore() {
        for unsafe entry in unsafe replaced {
            if let method = unsafe method(entry.name, classMethod: entry.isClassMethod) {
                _ = unsafe method_setImplementation(method, entry.original)
            }
        }
        unsafe replaced = []
    }
}
