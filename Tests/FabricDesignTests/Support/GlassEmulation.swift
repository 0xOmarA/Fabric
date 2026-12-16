import AppKit
import CoreImage
import FabricTestViews
import FabricUI
import Foundation

/// A render's two passes (DESIGN.md 5.4 step 5).
struct RenderPasses {
    /// What AppKit drew; the pixel audits read it.
    let plain: NSBitmapImageRep
    /// The plain pass with 5.4's artefact corrections, written for the critic.
    let critic: NSBitmapImageRep
}

/// The offscreen stand-in for Liquid Glass and an active window (DESIGN.md 5.4, probe of 2026-10-08): offscreen,
/// `cacheDisplay` draws every `NSGlassEffectView` as an opaque fallback shape and the window as inactive. The render
/// therefore runs in passes:
///
/// 1. The backdrop: the content view with every glass view inside it hidden.
/// 2. The window: the frame view as AppKit draws it.
/// 3. Each glass view, in the content view and in the toolbar, is painted over its fallback from the backdrop (the
///    content behind it, blurred inside its own rect so neighbouring content does not bleed in, then tinted, rimmed
///    and shadowed), and its content is drawn again on top at full strength.
/// 4. A view of the content view's own that lies over glass on screen (Slack's menu card, emoji picker and modal with
///    its scrim, each the content view's last subview, over the conversation's hover bar and message box) is left out
///    of the backdrop and of the critic pass's base, and drawn again, with its own shadow, once the content's glass is
///    painted and before the toolbar's: offscreen the glass would otherwise be painted over it.
/// 5. The window controls are painted as an active window shows them.
///
/// These emulate the system's drawing for the critic; Fabric never draws them, and the critic never judges
/// translucency or vibrancy from a render, only that glass is present with the right shape.
@MainActor
enum GlassEmulation {
    /// The context Core Image filters run in, working in sRGB.
    static let images = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])

    /// The frame view's two passes (DESIGN.md 5.4 step 5): the plain pass as AppKit drew it, and the critic pass with
    /// glass emulated and the window controls painted active.
    static func render(frameView: NSView, contentView: NSView, toolbar: ToolbarKind, dark: Bool, scale: Int) throws(RenderFailure) -> RenderPasses {
        // The media viewer (DESIGN.md C71) covers the window's whole content with its backdrop: on screen the glass under
        // it (the message box, the hover bar) lies beneath it, so only the viewer's own glass is painted.
        let cover = contentView.subviews.last { $0.identifier?.rawValue == "fabric.design.media-viewer" && !$0.isHidden }
        func shown(_ view: NSView) -> Bool {
            cover.map { view.isDescendant(of: $0) } ?? true
        }
        let contentGlass = glassViews(in: contentView, excluding: nil).filter(shown)
        let bezelButtons = glassBezels(in: contentView).filter(shown)
        // A glass container draws its own offscreen fallback, in the window's appearance, under its glass: the
        // backdrop leaves it out too, or dark glass in a light render (the ring mirror over the list pane) blurs it in.
        let containers = glassContainers(in: contentView).filter(shown)
        let overlays = coveringViews(over: contentGlass.map { $0 as NSView } + bezelButtons.map { $0 as NSView }, in: contentView)
        // Hiding a view resigns the first responder inside it (a focused message box sits on glass), so the backdrop
        // pass keeps the responder and gives it back once the glass shows again.
        let window = ViewTreeIsland.window(of: contentView)
        let focus = RenderFocus(window?.firstResponder)
        // Glass never samples its own content on screen, but offscreen a hidden glass view's content still draws (the
        // message box's tools and edge showed through its blur; a split item's full-height sidebar glass, such as the
        // Settings window's pane list, left its labels and selection blurred into a halo), so the content is hidden with
        // it. The sidebar glass under the list pane keeps its content: its platter is drawn back from the backdrop
        // (`coveredByContent`).
        let glassContent = contentGlass.filter { !holdsListPane($0) }.compactMap(\.contentView).filter { !$0.isHidden }
        for glass in contentGlass {
            glass.isHidden = true
        }
        for content in glassContent {
            content.isHidden = true
        }
        for button in bezelButtons {
            button.isHidden = true
        }
        for container in containers {
            container.isHidden = true
        }
        for overlay in overlays {
            overlay.isHidden = true
        }
        contentView.needsDisplay = true
        let backdropRep = try WindowRenderer.snapshot(contentView, scale: scale)
        for glass in contentGlass {
            glass.isHidden = false
        }
        for content in glassContent {
            content.isHidden = false
        }
        for button in bezelButtons {
            button.isHidden = false
        }
        for container in containers {
            container.isHidden = false
        }
        for overlay in overlays {
            overlay.isHidden = false
        }
        focus?.restore(in: window)
        frameView.needsDisplay = true
        frameView.displayIfNeeded()
        let systemGlass = glassViews(in: frameView, excluding: contentView)
        var platters: [Platter] = []
        for glass in contentGlass + systemGlass {
            let inToolbar = systemGlass.contains(glass)
            let leaves = !inToolbar && isDark(glass) != dark
            platters.append(
                Platter(
                    glass: glass, rect: glass.convert(glass.bounds, to: nil), parts: try parts(of: glass, inToolbar: inToolbar, leaves: leaves, scale: scale),
                    inToolbar: inToolbar, coveredByContent: holdsListPane(glass)))
        }
        var bezels: [BezelPlatter] = []
        for button in bezelButtons {
            bezels.append(
                BezelPlatter(
                    button: button, rect: button.convert(button.bounds, to: nil), parts: try bezelParts(of: button, leaves: isDark(button) != dark, scale: scale)))
        }
        var covers: [Cover] = []
        for overlay in overlays {
            let pixels = try WindowRenderer.snapshot(overlay, scale: scale)
            covers.append(Cover(part: PlatterPart(image: pixels, rect: overlay.convert(overlay.bounds, to: nil)), shadow: overlay.shadow))
        }
        let final = try WindowRenderer.snapshot(frameView, scale: scale)
        guard let plain = final.copy() as? NSBitmapImageRep else {
            throw .snapshot
        }
        let critic = try overlays.isEmpty ? final : bare(frameView, hiding: overlays, focus: focus, scale: scale)
        // The toolbar's own control that holds the keyboard (the search field with its typed query, magnifier and clear
        // control): on screen it lies over any panel the content view opens under it, so it is drawn back last (A47).
        let toolbarFocus = try overlays.isEmpty ? nil : focusedToolbarControl(focus, outside: contentView, scale: scale)
        guard let backdrop = backdropRep.cgImage, let context = NSGraphicsContext(bitmapImageRep: critic) else {
            return RenderPasses(plain: plain, critic: critic)
        }
        let preference = toolbar == .preferencePanes
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // Offscreen, a glass view's fallback shape strokes a hairline just outside its rect (near black in dark, #B4B4B4
        // in light round the message box), which glass on screen never draws: its edge is the rim light inside its shape
        // (the HIG's dark glass, `glass/002`, `010`, `018`). The backdrop goes back under every content platter first,
        // before any is painted, so no platter's paint is drawn over by its neighbour's.
        for platter in platters where !platter.inToolbar && !platter.coveredByContent {
            Platters.restore(rect: platter.rect.insetBy(dx: -1, dy: -1), from: backdrop, contentView: contentView, scale: scale)
        }
        func paintPlatter(_ platter: Platter) {
            let backdropRect = contentView.convert(platter.rect, from: nil)
            let pixels = CGRect(
                x: backdropRect.minX * CGFloat(scale),
                y: (contentView.isFlipped ? contentView.bounds.height - backdropRect.maxY : backdropRect.minY) * CGFloat(scale),
                width: backdropRect.width * CGFloat(scale), height: backdropRect.height * CGFloat(scale)
            ).integral
            let glassDark = platter.inToolbar ? dark : isDark(platter.glass)
            // Glass takes its look from what is behind it: toolbar glass over a dark band (the main window's field) is
            // dark glass in both appearances, white 24 percent over the band with white glyphs (2.6.12's stand-ins,
            // 2.8: `toolbarGlassInk`), as the system draws it on screen.
            let onDarkBand = platter.inToolbar && !preference && Platters.isDark(backdrop, in: pixels)
            if platter.coveredByContent {
                // The system's sidebar glass under the list pane's opaque wash: on screen nothing of it shows (R6), so
                // the field it hides offscreen, its fallback's hairline just outside its edge included, is drawn back
                // from the backdrop and the wash over it.
                Platters.restore(rect: platter.rect.insetBy(dx: -1, dy: -1), from: backdrop, contentView: contentView, scale: scale)
                for part in platter.parts {
                    Platters.draw(part, ink: nil, dark: dark)
                }
                return
            }
            if preference && platter.inToolbar {
                Platters.paintFlat(rect: platter.rect, radius: platter.glass.cornerRadius, dark: dark)
            } else if onDarkBand {
                Platters.paint(
                    rect: platter.rect, radius: platter.glass.cornerRadius, backdrop: backdrop, backdropPixels: pixels, dark: true, tint: platter.glass.tintColor,
                    veil: 0.24)
            } else {
                Platters.paint(rect: platter.rect, radius: platter.glass.cornerRadius, backdrop: backdrop, backdropPixels: pixels, dark: glassDark, tint: platter.glass.tintColor)
            }
            for part in platter.parts {
                let ink: NSColor?
                if onDarkBand {
                    ink = dark ? NSColor(srgbHex: "#FBEFFF") : .white
                } else {
                    ink = platter.inToolbar ? .labelColor : nil
                }
                Platters.draw(part, ink: ink, dark: glassDark || onDarkBand)
            }
        }
        func paintBezel(_ bezel: BezelPlatter) {
            let backdropRect = contentView.convert(bezel.rect, from: nil)
            let pixels = CGRect(
                x: backdropRect.minX * CGFloat(scale),
                y: (contentView.isFlipped ? contentView.bounds.height - backdropRect.maxY : backdropRect.minY) * CGFloat(scale),
                width: backdropRect.width * CGFloat(scale), height: backdropRect.height * CGFloat(scale)
            ).integral
            let glassDark = isDark(bezel.button)
            Platters.paint(rect: bezel.rect, radius: bezel.radius, backdrop: backdrop, backdropPixels: pixels, dark: glassDark, tint: bezel.tint)
            for part in bezel.parts {
                Platters.draw(part, ink: nil, dark: glassDark)
            }
        }
        if overlays.isEmpty {
            platters.forEach(paintPlatter)
            bezels.forEach(paintBezel)
        } else {
            // The content's glass, then what covers it, then the toolbar's glass, which lies over the content view.
            platters.filter { !$0.inToolbar }.forEach(paintPlatter)
            bezels.forEach(paintBezel)
            covers.forEach(Platters.cover)
            platters.filter(\.inToolbar).forEach(paintPlatter)
            toolbarFocus.map(Platters.cover)
        }
        WindowControls.paintActive(in: frameView, dark: dark)
        NSGraphicsContext.restoreGraphicsState()
        return RenderPasses(plain: plain, critic: critic)
    }

    /// The content view's shown subviews that lie over any of `glass` on screen: later in the content view's subviews
    /// than the subview holding that glass, within 12 pt of it (a painted platter's shadow), and holding no glass of their
    /// own, which is painted as glass.
    static func coveringViews(over glass: [NSView], in contentView: NSView) -> [NSView] {
        let tops = contentView.subviews
        func top(of view: NSView) -> Int? {
            tops.firstIndex { view === $0 || view.isDescendant(of: $0) }
        }
        let placed = glass.compactMap { view in top(of: view).map { (index: $0, rect: view.convert(view.bounds, to: nil).insetBy(dx: -12, dy: -12)) } }
        return tops.enumerated().compactMap { index, view in
            guard !view.isHidden, view.bounds.width > 0, glassViews(in: view, excluding: nil).isEmpty, glassBezels(in: view).isEmpty else {
                return nil
            }
            let rect = view.convert(view.bounds, to: nil)
            return placed.contains { $0.index < index && $0.rect.intersects(rect) } ? view : nil
        }
    }

    /// The frame view drawn with `overlays` hidden, the critic pass's base when views cover glass; the first responder
    /// that hiding them resigns is given back.
    private static func bare(_ frameView: NSView, hiding overlays: [NSView], focus: RenderFocus?, scale: Int) throws(RenderFailure) -> NSBitmapImageRep {
        for overlay in overlays {
            overlay.isHidden = true
        }
        frameView.needsDisplay = true
        frameView.displayIfNeeded()
        let drawn: Result<NSBitmapImageRep, RenderFailure>
        do throws(RenderFailure) {
            drawn = .success(try WindowRenderer.snapshot(frameView, scale: scale))
        } catch {
            drawn = .failure(error)
        }
        for overlay in overlays {
            overlay.isHidden = false
        }
        focus?.restore(in: ViewTreeIsland.window(of: frameView))
        frameView.needsDisplay = true
        frameView.displayIfNeeded()
        return try drawn.get()
    }

    /// The control outside the content view (in the toolbar) that holds the keyboard, drawn by itself with its field
    /// editor, as a cover to put back over the panel and the toolbar's glass; nil when focus is in the content view.
    private static func focusedToolbarControl(_ focus: RenderFocus?, outside contentView: NSView, scale: Int) throws(RenderFailure) -> Cover? {
        guard let control = focus?.owner as? NSView, !control.isHiddenOrHasHiddenAncestor, !control.isDescendant(of: contentView) else {
            return nil
        }
        return Cover(part: PlatterPart(image: try WindowRenderer.snapshot(control, scale: scale), rect: control.convert(control.bounds, to: nil)), shadow: nil)
    }

    /// Saves the native field that owns a shared editor so the hidden backdrop pass can reattach it.
    @MainActor
    private struct RenderFocus {
        /// The original control, or the responder itself when it has no field editor.
        let owner: NSResponder
        /// The selection a shared field editor held before AppKit detached it.
        let selection: NSRange?

        /// Records the field and its selection while its native editor still belongs to it.
        init?(_ responder: NSResponder?) {
            guard let responder else { return nil }
            if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSTextField {
                owner = field
                selection = editor.selectedRange()
            } else {
                owner = responder
                selection = nil
            }
        }

        /// Returns focus to the control so AppKit can attach a valid field editor again.
        func restore(in window: NSWindow?) {
            guard let window else { return }
            if let field = owner as? NSTextField, let selection {
                if let editor = field.currentEditor(), window.firstResponder === editor { return }
                if window.makeFirstResponder(field) {
                    field.currentEditor()?.selectedRange = selection
                }
            } else if window.firstResponder !== owner {
                window.makeFirstResponder(owner)
            }
        }
    }

    /// The glyph and words of a glass bezel button: the whole button, or, when its appearance differs from the window's,
    /// its image and text subviews one by one, without the bezel's offscreen fallback.
    /// A piece that cannot be snapshotted fails the render, so a bezel never shows its platter without its glyph.
    static func bezelParts(of button: NSButton, leaves: Bool, scale: Int) throws(RenderFailure) -> [PlatterPart] {
        let leaf = button.subviews.filter { !$0.isHidden && ($0 is NSImageView || $0 is NSTextField) }
        // A button whose cell draws its symbol has no leaf view: the button itself is drawn, which offscreen draws no bezel.
        let pieces: [NSView] = leaves && !leaf.isEmpty ? leaf : [button]
        var parts: [PlatterPart] = []
        for piece in pieces where piece.bounds.width > 0 && piece.bounds.height > 0 {
            parts.append(PlatterPart(image: try WindowRenderer.snapshot(piece, scale: scale), rect: piece.convert(piece.bounds, to: nil)))
        }
        return parts
    }

    /// Whether `view` draws in a dark appearance: a view under one that sets its own appearance (the call window and
    /// the ring mirror over the list pane, dark in both appearances) keeps it whatever the render's appearance. A glass
    /// view reports the window's appearance as its own, so its content (or a button's last subview) is read instead.
    static func isDark(_ view: NSView) -> Bool {
        let probe = (view as? NSGlassEffectView)?.contentView ?? view.subviews.last ?? view
        return probe.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The shown glass bezel buttons (`bezelStyle = .glass`) under `root`: offscreen they draw no bezel at all, so the
    /// critic pass paints each as glass, filled with its `bezelColor` at the primary prominence (DESIGN.md 5.4).
    static func glassBezels(in root: NSView) -> [NSButton] {
        var found: [NSButton] = []
        func walk(_ view: NSView) {
            if let button = view as? NSButton, button.bezelStyle == .glass, button.isBordered, !button.isHiddenOrHasHiddenAncestor, button.bounds.width > 0 {
                found.append(button)
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The shown glass containers under `root`.
    static func glassContainers(in root: NSView) -> [NSGlassEffectContainerView] {
        var found: [NSGlassEffectContainerView] = []
        func walk(_ view: NSView) {
            if let container = view as? NSGlassEffectContainerView, !container.isHiddenOrHasHiddenAncestor {
                found.append(container)
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// Whether `glass` is the system's sidebar glass holding the list pane, whose wash covers it whole (2.9.5).
    static func holdsListPane(_ glass: NSGlassEffectView) -> Bool {
        func holds(_ view: NSView) -> Bool {
            view.identifier == ShellIdentifier.listPane || view.subviews.contains(where: holds)
        }
        return holds(glass)
    }

    /// The shown glass views under `root`, skipping the subtree of `excluded`.
    static func glassViews(in root: NSView, excluding excluded: NSView?) -> [NSGlassEffectView] {
        var found: [NSGlassEffectView] = []
        func walk(_ view: NSView) {
            if let excluded, view === excluded {
                return
            }
            if let glass = view as? NSGlassEffectView, !glass.isHiddenOrHasHiddenAncestor, glass.bounds.width > 0 {
                found.append(glass)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The pieces of a glass view's content drawn again over the emulated platter: toolbar buttons and labels on their
    /// own (offscreen a label draws fainter than its symbol, so each is brought to full strength separately), else the
    /// whole content view. In the toolbar a button's symbol is drawn from its image, centred in the button, because the
    /// system's toolbar buttons draw through hosted layers that an offscreen snapshot leaves empty; a disabled one
    /// draws at 42 percent, as the system dims it (3.3.2). The search field is snapshotted whole (its glyph and its
    /// placeholder). A piece that cannot be snapshotted fails the render, so a platter never shows without its content
    /// (the message box beside the profile panel drew as an empty rounded rectangle while its snapshot was refused).
    private static func parts(of glass: NSGlassEffectView, inToolbar: Bool, leaves: Bool, scale: Int) throws(RenderFailure) -> [PlatterPart] {
        var pieces: [NSView] = []
        var glyphs: [NSButton] = []
        func collect(_ view: NSView) {
            if inToolbar, view is NSSearchField {
                pieces.append(view)
                return
            }
            if inToolbar, let button = view as? NSButton, button.image != nil {
                glyphs.append(button)
                return
            }
            let name = NSStringFromClass(type(of: view))
            if name == "NSToolbarButton" || name == "NSToolbarLabelStack" {
                pieces.append(view)
                return
            }
            view.subviews.forEach(collect)
        }
        let holder = glass.contentView ?? glass.subviews.first { NSStringFromClass(type(of: $0)).contains("ContentHolder") }
        if let holder {
            collect(holder)
            if pieces.isEmpty && glyphs.isEmpty {
                // Glass whose content takes another appearance than the window (the call window's and the ring mirror's
                // dark glass in a light render) draws its offscreen fallback in the window's appearance behind a
                // snapshot of the whole content, so its pieces are snapshotted one by one.
                pieces = leaves ? holder.subviews.filter { !$0.isHidden } : [holder]
            }
        }
        let strength = holder.map(disabledStrength(of:)) ?? 1
        var snapshots: [PlatterPart] = []
        for piece in pieces where !piece.isHiddenOrHasHiddenAncestor && piece.bounds.width > 0 && piece.bounds.height > 0 {
            snapshots.append(PlatterPart(image: try WindowRenderer.snapshot(piece, scale: scale), rect: piece.convert(piece.bounds, to: nil), strength: strength))
        }
        let symbols: [PlatterPart] = glyphs.compactMap { button in
            guard !button.isHiddenOrHasHiddenAncestor, button.bounds.width > 0 else {
                return nil
            }
            return glyph(of: button)
        }
        return snapshots + symbols
    }

    /// How strongly the content of a glass view's `holder` draws once brought to full strength: where its buttons are
    /// all disabled (a call control while the call is on hold or connecting), the alpha its glyph is tinted with, so a
    /// `disabledGlyph` (tertiary label) glyph keeps its faint look instead of being lifted to opaque with everything
    /// else; 1 otherwise, and for a glyph whose tint is opaque (an on control's dark glyph on its dimmed disc).
    private static func disabledStrength(of holder: NSView) -> CGFloat {
        let shown = holder.subviews.filter { !$0.isHidden }
        let controls = shown.compactMap { $0 as? NSButton }
        guard !controls.isEmpty, controls.allSatisfy({ !$0.isEnabled }),
            let tint = shown.compactMap({ ($0 as? NSImageView)?.contentTintColor }).first
        else {
            return 1
        }
        var alpha: CGFloat = 1
        holder.effectiveAppearance.performAsCurrentDrawingAppearance {
            alpha = tint.usingColorSpace(.sRGB)?.alphaComponent ?? 1
        }
        return alpha
    }

    /// `button`'s image drawn opaque and centred in the button's bounds at the window's scale, with the strength of its state.
    private static func glyph(of button: NSButton) -> PlatterPart? {
        guard let image = button.image else {
            return nil
        }
        let size = button.bounds.size
        guard let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.clear.setFill()
        CGRect(origin: .zero, size: size).fill(using: .copy)
        let drawn = CGRect(x: (size.width - image.size.width) / 2, y: (size.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
        image.draw(in: drawn.integral, from: .zero, operation: .sourceOver, fraction: 1)
        NSColor.black.setFill()
        CGRect(origin: .zero, size: size).fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        return PlatterPart(image: rep, rect: button.convert(button.bounds, to: nil), strength: button.isEnabled ? 1 : 0.42)
    }

    /// One glass view to paint.
    private struct Platter {
        /// The glass view.
        let glass: NSGlassEffectView
        /// Its rect in window coordinates.
        let rect: NSRect
        /// Its content, snapshotted before the final pass.
        let parts: [PlatterPart]
        /// Whether it belongs to the toolbar rather than the content.
        let inToolbar: Bool
        /// Whether opaque content covers it whole, so none of the glass shows (the list pane's wash).
        let coveredByContent: Bool
    }
}

/// A view drawn back over the painted glass it covers on screen, with the shadow it draws.
struct Cover {
    /// Its pixels and where they go.
    let part: PlatterPart
    /// Its shadow (`NSView.shadow`), drawn from its pixels as AppKit draws it.
    let shadow: NSShadow?
}

/// One glass bezel button to paint.
private struct BezelPlatter {
    /// The button.
    let button: NSButton
    /// Its rect in window coordinates.
    let rect: NSRect
    /// Its glyph and words, snapshotted before the final pass.
    let parts: [PlatterPart]

    /// The bezel's corner: a capsule or a circle.
    var radius: CGFloat {
        rect.height / 2
    }

    /// The fill of a primary tint, resolved in the button's appearance.
    @MainActor var tint: NSColor? {
        guard button.tintProminence == .primary, let colour = button.bezelColor else {
            return nil
        }
        var resolved = colour
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(cgColor: colour.cgColor) ?? colour
        }
        return resolved
    }
}

/// Which toolbar a window has, which decides how its glass is painted: a settings window's preference panes show a
/// platter only on the selected pane [M 45a].
enum ToolbarKind {
    /// A main window's toolbar.
    case standard
    /// A settings window's toolbar of preference panes.
    case preferencePanes
}

/// A piece of glass content snapshotted on its own.
struct PlatterPart {
    /// Its pixels.
    let image: NSBitmapImageRep
    /// Where it goes, in window coordinates.
    let rect: NSRect
    /// How strongly it draws once brought to full strength: 1, or 0.42 for a disabled toolbar button.
    var strength: CGFloat = 1
}

/// Painting emulated glass platters (the tint values reproduce the owner's dark captures: the composer field #3C3C3C
/// over #1E1E1E, toolbar circles #424146 over the sidebar; light uses the same recipe with a white veil).
@MainActor
enum Platters {
    /// Paints a platter at `rect` from `backdropPixels` of `backdrop`.
    static func paint(rect: NSRect, radius: CGFloat, backdrop: CGImage, backdropPixels: CGRect, dark: Bool, tint: NSColor?, veil: CGFloat? = nil) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let corner = min(radius, rect.height / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
        context.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.32 : 0.10)
        shadow.shadowBlurRadius = dark ? 6 : 10
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        (dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
        path.fill()
        context.restoreGState()
        context.saveGState()
        path.addClip()
        let scale = backdropPixels.width / max(1, rect.width)
        let blurred = CIImage(cgImage: backdrop).cropped(to: backdropPixels).clampedToExtent().applyingGaussianBlur(sigma: 7 * Double(scale))
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6, kCIInputBrightnessKey: 0])
        if let image = GlassEmulation.images.createCGImage(blurred, from: backdropPixels) {
            NSImage(cgImage: image, size: rect.size).draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        }
        if let tint {
            tint.withAlphaComponent(0.92).setFill()
        } else if let veil {
            NSColor.white.withAlphaComponent(veil).setFill()
        } else {
            (dark ? NSColor.white.withAlphaComponent(0.13) : NSColor.white.withAlphaComponent(0.62)).setFill()
        }
        rect.fill(using: .sourceOver)
        rim(rect: rect, radius: corner, dark: dark, tinted: tint != nil, in: context)
        context.restoreGState()
        if !dark && tint == nil {
            NSColor.black.withAlphaComponent(0.07).setStroke()
            let edge = NSBezierPath(roundedRect: rect.insetBy(dx: -0.25, dy: -0.25), xRadius: corner + 0.25, yRadius: corner + 0.25)
            edge.lineWidth = 0.5
            edge.stroke()
        }
    }

    /// Whether the backdrop's `pixels` (Core Image's coordinates, as `paint` crops them) average to a dark colour (relative luminance below 0.3): glass over them takes
    /// its dark look.
    static func isDark(_ backdrop: CGImage, in pixels: CGRect) -> Bool {
        let source = CIImage(cgImage: backdrop)
        let average = source.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: pixels)])
        guard let sample = GlassEmulation.images.createCGImage(average, from: CGRect(x: 0, y: 0, width: 1, height: 1)),
            let colour = NSBitmapImageRep(cgImage: sample).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)
        else {
            return false
        }
        let luminance = 0.2126 * colour.redComponent + 0.7152 * colour.greenComponent + 0.0722 * colour.blueComponent
        return luminance < 0.3
    }

    /// Draws the backdrop's pixels under `rect` (window coordinates) back over the frame view's pass.
    static func restore(rect: NSRect, from backdrop: CGImage, contentView: NSView, scale: Int) {
        let local = contentView.convert(rect, from: nil)
        let top = contentView.isFlipped ? local.minY : contentView.bounds.height - local.maxY
        let pixels = CGRect(x: local.minX * CGFloat(scale), y: top * CGFloat(scale), width: local.width * CGFloat(scale), height: local.height * CGFloat(scale))
            .integral
        guard let piece = backdrop.cropping(to: pixels) else {
            return
        }
        NSImage(cgImage: piece, size: rect.size).draw(in: rect, from: .zero, operation: .copy, fraction: 1)
    }

    /// Glass over a flat window background (a settings toolbar's selected pane): the veil and rim without a backdrop.
    static func paintFlat(rect: NSRect, radius: CGFloat, dark: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        NSColor.windowBackgroundColor.setFill()
        rect.insetBy(dx: -1.5, dy: -1.5).fill()
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        context.saveGState()
        (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.9)).setFill()
        path.fill()
        rim(rect: rect, radius: radius, dark: dark, tinted: false, in: context)
        context.restoreGState()
    }

    /// Draws `cover` over the painted glass as AppKit drew it: its own alpha (a modal's scrim stays a scrim), never
    /// brought to full strength, with its shadow.
    static func cover(_ cover: Cover) {
        guard let image = cover.part.image.cgImage else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        cover.shadow?.set()
        NSImage(cgImage: image, size: cover.part.rect.size).draw(in: cover.part.rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Draws `part` over a platter at full strength, recoloured with `ink` when given.
    static func draw(_ part: PlatterPart, ink: NSColor?, dark: Bool) {
        guard let image = part.image.cgImage else {
            return
        }
        let strong = fullStrength(image) ?? image
        let drawn = NSImage(size: part.rect.size, flipped: false) { bounds in
            NSImage(cgImage: strong, size: part.rect.size).draw(in: bounds)
            if let ink {
                NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                    ink.setFill()
                    bounds.fill(using: .sourceAtop)
                }
            }
            return true
        }
        drawn.draw(in: part.rect, from: .zero, operation: .sourceOver, fraction: part.strength)
    }

    /// `image` with its alpha scaled so its strongest pixel is opaque: offscreen, glyphs on glass draw in the
    /// translucent inactive style, and an active window draws them solid.
    private static func fullStrength(_ image: CGImage) -> CGImage? {
        let source = CIImage(cgImage: image)
        let maximum = source.applyingFilter("CIAreaMaximumAlpha", parameters: [kCIInputExtentKey: CIVector(cgRect: source.extent)])
        var peak: CGFloat = 1
        if let sample = GlassEmulation.images.createCGImage(maximum, from: CGRect(x: 0, y: 0, width: 1, height: 1)),
            let data = sample.dataProvider?.data as Data?, data.count >= 4
        {
            let bytes = [UInt8](data)
            peak = CGFloat(sample.alphaInfo == .premultipliedFirst || sample.alphaInfo == .first ? bytes[0] : bytes[3]) / 255
        }
        let factor = peak > 0 ? 1 / peak : 1
        let output = source.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: factor, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: factor, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: factor, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: factor),
            ]
        ).applyingFilter("CIColorClamp")
        return GlassEmulation.images.createCGImage(output, from: output.extent)
    }

    /// A 1 pt inner rim, brightest at the top and picking up again at the bottom.
    private static func rim(rect: NSRect, radius: CGFloat, dark: Bool, tinted: Bool, in context: CGContext) {
        let inner = max(0, radius - 0.5)
        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: inner, yRadius: inner)
        rim.lineWidth = 1
        context.saveGState()
        context.addPath(rim.cgPath)
        context.replacePathWithStrokedPath()
        context.clip()
        let top: NSColor = dark ? .white.withAlphaComponent(tinted ? 0.45 : 0.30) : .white
        let middle: NSColor = dark ? .white.withAlphaComponent(0.05) : .white.withAlphaComponent(0.35)
        let bottom: NSColor = dark ? .white.withAlphaComponent(0.16) : .white.withAlphaComponent(0.8)
        NSGradient(colorsAndLocations: (top, 0), (middle, 0.55), (bottom, 1))?.draw(in: rect, angle: -90)
        context.restoreGState()
    }
}

/// The traffic lights of an active window (an offscreen app is never active, so they draw as grey discs): a vertical
/// gradient sampled from capture 09 with a light rim, and grey for a disabled control [M 45a].
@MainActor
enum WindowControls {
    /// Paints every window control under `root` into the current context.
    static func paintActive(in root: NSView, dark: Bool) {
        let gradients: [WindowControlKind: [String]] = [
            .close: ["#F05349", "#EF6965"], .minimize: ["#F8B400", "#FFCD2D"], .zoom: ["#23C000", "#5DC343"],
        ]
        func walk(_ view: NSView) {
            let name = NSStringFromClass(type(of: view))
            if name.hasPrefix("_NSTheme"), name.hasSuffix("Widget") {
                let kind: WindowControlKind = name.contains("Close") ? .close : name.contains("Zoom") ? .zoom : .minimize
                let rect = view.convert(view.bounds, to: nil)
                let disc = NSBezierPath(ovalIn: rect)
                let enabled = (view as? NSControl)?.isEnabled ?? true
                guard enabled else {
                    (NSColor(srgbHex: dark ? "#444347" : "#D4D4D6") ?? .gray).setFill()
                    disc.fill()
                    return
                }
                let colours = (gradients[kind] ?? []).compactMap(NSColor.init(srgbHex:))
                NSGradient(colors: colours)?.draw(in: disc, angle: -90)
                NSGraphicsContext.saveGraphicsState()
                if let context = NSGraphicsContext.current?.cgContext {
                    let rim = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                    rim.lineWidth = 1
                    context.addPath(rim.cgPath)
                    context.replacePathWithStrokedPath()
                    context.clip()
                    NSGradient(
                        colorsAndLocations: (.white.withAlphaComponent(0.55), 0), (.white.withAlphaComponent(0), 0.5), (.white.withAlphaComponent(0.45), 1)
                    )?.draw(in: rect, angle: 90)
                }
                NSGraphicsContext.restoreGraphicsState()
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
    }

    /// The three window controls.
    private enum WindowControlKind {
        /// Close.
        case close
        /// Minimise.
        case minimize
        /// Zoom.
        case zoom
    }
}

/// sRGB colours from hex strings, for the captured values the emulation reproduces.
extension NSColor {
    /// The sRGB colour of `#RRGGBB`, or `nil`.
    convenience init?(srgbHex hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.utf8.count == 6, let value = UInt32(digits, radix: 16) else {
            return nil
        }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
