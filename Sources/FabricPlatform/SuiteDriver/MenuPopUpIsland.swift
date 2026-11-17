internal import AppKit

/// FabricPlatform's unsafe island for the in-app driver's catch of a menu built at a press (BB 1.6): a control that
/// builds its menu when it is pressed (an AppKit button whose action makes a menu and pops it up, SwiftUI's `Menu`)
/// hands that menu to AppKit only in the call that shows it, `popUp(positioning:at:in:)` or
/// `popUpContextMenu(_:with:for:)`, which then runs the menu's tracking loop; a test copy that is not frontmost cannot
/// leave that loop. AppKit offers no safe way to be told of the menu before it tracks, so `install` replaces the
/// implementations of those three NSMenu methods with ones that first offer the menu to `MenuBuiltAtPress.offer(_:)` and
/// call AppKit's own when it declines; `inPlace` reads back that the replacements are the methods' implementations, so a
/// test calls a pop-up only once it knows the call returns at once.
///
/// Safety: `install` runs once, on the main thread, and only in a test copy whose suite driver listener started (the
/// suite gate of `SuiteDriverListener`); a person's copy never replaces anything. Each replacement is a block of the
/// method's exact Objective-C signature, and each keeps AppKit's original implementation, read before it is replaced
/// and never released, which it calls with the same arguments whenever the catch is not armed or declines, so a menu
/// nobody asked for behaves as before. No pointer is kept past a call.
@MainActor
package enum MenuPopUpIsland {
    /// Whether the replacements are in place.
    private static var installed = false

    /// `-[NSMenu popUpMenuPositioningItem:atLocation:inView:]`.
    private typealias PopUp = @convention(c) (NSMenu, Selector, NSMenuItem?, NSPoint, NSView?) -> Bool
    /// `+[NSMenu popUpContextMenu:withEvent:forView:]`.
    private typealias Context = @convention(c) (AnyClass, Selector, NSMenu, NSEvent, NSView?) -> Void
    /// `+[NSMenu popUpContextMenu:withEvent:forView:withFont:]`.
    private typealias ContextFont = @convention(c) (AnyClass, Selector, NSMenu, NSEvent, NSView?, NSFont?) -> Void

    /// The implementations `install` set, by method; empty before it ran.
    private static var replaced: [(owner: AnyClass, name: Selector, isClassMethod: Bool, implementation: IMP)] = unsafe []

    /// Whether each of the three methods still has the implementation `install` gave it.
    package static var inPlace: Bool {
        let entries = unsafe replaced
        guard unsafe entries.count == 3 else { return false }
        return unsafe entries.allSatisfy { entry in
            let method = unsafe (entry.isClassMethod ? class_getClassMethod(entry.owner, entry.name) : class_getInstanceMethod(entry.owner, entry.name))
            return unsafe method.map { unsafe method_getImplementation($0) == entry.implementation } ?? false
        }
    }

    /// Replaces the three methods once. `offer` answers nil when it declines the menu, and otherwise whether an item of
    /// it was chosen, the answer AppKit's pop-up gives; AppKit's own method is then not called and the menu never shows.
    static func install(_ offer: @escaping @MainActor (NSMenu) -> Bool?) {
        guard !installed else { return }
        installed = true
        let popUpName = #selector(NSMenu.popUp(positioning:at:in:))
        if let method = unsafe class_getInstanceMethod(NSMenu.self, popUpName) {
            let original = unsafe unsafeBitCast(method_getImplementation(method), to: PopUp.self)
            let replacement: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, item, location, view in
                MainActor.assumeIsolated { offer(menu) } ?? original(menu, popUpName, item, location, view)
            }
            let implementation = unsafe imp_implementationWithBlock(replacement)
            _ = unsafe method_setImplementation(method, implementation)
            unsafe replaced.append((NSMenu.self, popUpName, false, implementation))
        }
        let contextName = #selector(NSMenu.popUpContextMenu(_:with:for:))
        if let method = unsafe class_getClassMethod(NSMenu.self, contextName) {
            let original = unsafe unsafeBitCast(method_getImplementation(method), to: Context.self)
            let replacement: @convention(block) (AnyClass, NSMenu, NSEvent, NSView?) -> Void = { owner, menu, event, view in
                if MainActor.assumeIsolated({ offer(menu) }) == nil {
                    original(owner, contextName, menu, event, view)
                }
            }
            let implementation = unsafe imp_implementationWithBlock(replacement)
            _ = unsafe method_setImplementation(method, implementation)
            unsafe replaced.append((NSMenu.self, contextName, true, implementation))
        }
        let fontName = NSSelectorFromString("popUpContextMenu:withEvent:forView:withFont:")
        if let method = unsafe class_getClassMethod(NSMenu.self, fontName) {
            let original = unsafe unsafeBitCast(method_getImplementation(method), to: ContextFont.self)
            let replacement: @convention(block) (AnyClass, NSMenu, NSEvent, NSView?, NSFont?) -> Void = { owner, menu, event, view, font in
                if MainActor.assumeIsolated({ offer(menu) }) == nil {
                    original(owner, fontName, menu, event, view, font)
                }
            }
            let implementation = unsafe imp_implementationWithBlock(replacement)
            _ = unsafe method_setImplementation(method, implementation)
            unsafe replaced.append((NSMenu.self, fontName, true, implementation))
        }
    }
}
