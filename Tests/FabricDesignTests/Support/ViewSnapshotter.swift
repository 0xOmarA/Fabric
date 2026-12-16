import AppKit
import CoreText
import FabricComponents
import FabricTestHarness
import FabricTestViews
import FabricTextLayout
import FabricUI
import Foundation

/// Reads a window's view tree into sidecar records (DESIGN.md 5.4 step 6): for every view its class and origin, frame
/// in window points from the top-left corner, visibility, alpha, glass, resolved colours in sRGB with their roles, text
/// runs, symbols, accessibility element and next key view.
///
/// Colours resolve in each view's own effective appearance, the way AppKit draws them, so a colour captured in the
/// wrong appearance (a `CGColor` taken from a dynamic colour while the window was light) shows up as the value it
/// draws, not as its role's correct value.
@MainActor
enum ViewSnapshotter {
    /// The records of every view of `window` and the index of its initial first responder.
    static func snapshot(of window: NSWindow) -> WindowSnapshot {
        guard let root = FrameView.of(window) else {
            return WindowSnapshot(views: [], initialKeyView: nil, indices: [:])
        }
        var walk = TreeWalk(windowHeight: root.bounds.height)
        walk.visit(root, parent: nil)
        return WindowSnapshot(
            views: walk.records(resolvingKeyViews: true), initialKeyView: window.initialFirstResponder.flatMap(walk.index(of:)), indices: walk.indices)
    }

    /// The menus `menus` as sidecar records, validated first so each item's enabled state is what a click would see.
    static func menus(_ menus: [NSMenu]) -> [SidecarMenu] {
        menus.map(record(of:))
    }

    /// One menu's record.
    private static func record(of menu: NSMenu) -> SidecarMenu {
        menu.update()
        return SidecarMenu(
            title: menu.title,
            items: menu.items.map { item in
                SidecarMenuItem(
                    title: item.isSeparatorItem ? "" : item.title, key: keyText(of: item), enabled: item.isEnabled ? .enabled : .disabled,
                    symbol: item.image.flatMap(SymbolNames.name(of:)), submenu: item.submenu.map { [record(of: $0)] } ?? [])
            })
    }

    /// An item's key equivalent with its modifier glyphs (`⌥⌘F`), or `nil`.
    private static func keyText(of item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else {
            return nil
        }
        let flags = item.keyEquivalentModifierMask
        let modifiers = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { flags.contains($0.0) }.map(\.1).joined()
        return modifiers + item.keyEquivalent.uppercased()
    }
}

/// A window's view records and where its key-view loop starts.
struct WindowSnapshot {
    /// The records, the frame view first.
    let views: [SidecarView]
    /// The index of the window's initial first responder, when it names one in the tree.
    let initialKeyView: Int?
    /// Each walked view's index.
    let indices: [ObjectIdentifier: Int]

    /// The index of `view` in the records, when it was walked.
    func index(of view: NSView) -> Int? {
        indices[ObjectIdentifier(view)]
    }
}

/// One depth-first walk over a view tree.
@MainActor
private struct TreeWalk {
    /// The window's height in points, to turn AppKit's bottom-left window coordinates into top-left ones.
    let windowHeight: CGFloat
    /// The records so far, by index.
    private var collected: [Partial] = []
    /// Each visited view's index.
    private(set) var indices: [ObjectIdentifier: Int] = [:]

    /// A walk over a window of `windowHeight` points.
    init(windowHeight: CGFloat) {
        self.windowHeight = windowHeight
    }

    /// Records `view` and its subviews; `container` is the index of the nearest glass container around `view`.
    mutating func visit(_ view: NSView, parent: Int?, container: Int? = nil) {
        let id = collected.count
        indices[ObjectIdentifier(view)] = id
        collected.append(Partial(view: view, record: record(of: view, id: id, parent: parent, container: container)))
        let inner = view is NSGlassEffectContainerView ? id : container
        for subview in view.subviews {
            visit(subview, parent: id, container: inner)
        }
    }

    /// The index of `view` in the walk, when it was visited.
    func index(of view: NSView) -> Int? {
        indices[ObjectIdentifier(view)]
    }

    /// The records with each next key view resolved to its index when it lies in the walked tree.
    func records(resolvingKeyViews: Bool) -> [SidecarView] {
        collected.map { partial in
            let next = ViewTreeIsland.nextKeyView(of: partial.view).flatMap { indices[ObjectIdentifier($0)] }
            let record = partial.record
            return SidecarView(
                id: record.id, parent: record.parent, className: record.className, origin: record.origin, identifier: record.identifier,
                region: record.region, frame: record.frame, visibility: record.visibility, alpha: record.alpha, glass: record.glass,
                colours: record.colours, textRuns: record.textRuns, symbols: record.symbols, accessibility: record.accessibility,
                nextKeyView: next, control: record.control, bubble: record.bubble, glassFacts: record.glassFacts, layer: record.layer, row: record.row)
        }
    }

    /// The record of one view, its next key view still unresolved.
    private func record(of view: NSView, id: Int, parent: Int?, container: Int?) -> SidecarView {
        let className = NSStringFromClass(type(of: view))
        let identifier = view.identifier?.rawValue
        return SidecarView(
            id: id, parent: parent, className: className, origin: ClassOrigin.of(type(of: view)), identifier: identifier,
            region: identifier.flatMap(DesignRegion.init(identifier:)) ?? Self.systemRegion(of: view, className: className),
            frame: windowRect(of: view.bounds, in: view), visibility: view.isHidden ? .hidden : view.isHiddenOrHasHiddenAncestor ? .hiddenByAncestor : .shown,
            alpha: Double(view.alphaValue), glass: Self.glass(of: view), colours: colours(of: view), textRuns: textRuns(of: view),
            symbols: symbols(of: view), accessibility: Self.accessibility(of: view), nextKeyView: nil,
            control: Self.control(of: view), bubble: nil, glassFacts: Self.glassFacts(of: view, container: container), layer: Self.layerFacts(of: view),
            row: Self.row(of: view))
    }

    /// Whether `view` is a table row and whether its table selected it.
    private static func row(of view: NSView) -> RowSelection {
        guard let row = view as? NSTableRowView else {
            return .notARow
        }
        return row.isSelected ? .selected : .unselected
    }

    /// The glass facts of `view` (DESIGN.md 5.4 step 6) when it is a glass view, container or bezel.
    private static func glassFacts(of view: NSView, container: Int?) -> SidecarGlassFacts? {
        if let glass = view as? NSGlassEffectView {
            let stray = glass.subviews.filter { $0 !== glass.contentView && !NSStringFromClass(type(of: $0)).hasPrefix("_") }.count
            return SidecarGlassFacts(
                cornerRadius: Double(glass.cornerRadius), container: container, interactivity: interactivity(of: glass),
                tintColour: glass.tintColor.flatMap { Resolved.record($0, slot: .tint, in: glass.effectiveAppearance)?.colour },
                subviewsBesideContent: stray)
        }
        if view is NSGlassEffectContainerView {
            return SidecarGlassFacts(cornerRadius: 0, container: container, interactivity: .passive)
        }
        if let button = view as? NSButton, button.bezelStyle == .glass, button.isBordered {
            let prominence: GlassTintProminence =
                switch button.tintProminence {
                case .none: .none
                case .primary: .primary
                case .secondary: .secondary
                default: .automatic
                }
            return SidecarGlassFacts(
                cornerRadius: Double(view.layer?.cornerRadius ?? 0), container: container, interactivity: .interactive, tintProminence: prominence,
                bezelRole: button.bezelColor.flatMap { Resolved.record($0, slot: .tint, in: button.effectiveAppearance)?.role })
        }
        return nil
    }

    /// Whether `glass` responds to interaction: `effectIsInteractive` is macOS 27 API, and before it no glass does.
    private static func interactivity(of glass: NSGlassEffectView) -> GlassInteractivity {
        if #available(macOS 27.0, *) {
            return glass.effectIsInteractive ? .interactive : .passive
        }
        return .passive
    }

    /// The shadow, border and filters of `view`'s own layer, its vibrancy and whether it is a material.
    private static func layerFacts(of view: NSView) -> SidecarLayerFacts {
        var effects: [LayerEffect] = []
        if let layer = view.layer {
            if layer.shadowOpacity > 0, layer.shadowColor != nil {
                effects.append(.shadow)
            }
            if layer.borderWidth > 0 {
                effects.append(.border)
            }
            if !(layer.backgroundFilters ?? []).isEmpty {
                effects.append(.backgroundFilters)
            }
            if layer.compositingFilter != nil {
                effects.append(.compositingFilter)
            }
        }
        let radius = view.layer.map { Double($0.cornerRadius) }.flatMap { $0 > 0 ? $0 : nil }
        return SidecarLayerFacts(
            effects: effects, vibrancy: view.allowsVibrancy ? .allows : .refused, material: view is NSVisualEffectView ? .visualEffectView : .none,
            cornerRadius: radius)
    }

    /// `rect` of `view` in window points from the top-left corner.
    func windowRect(of rect: NSRect, in view: NSView) -> DesignRect {
        let inWindow = view.convert(rect, to: nil)
        return DesignRect(
            x: Double(inWindow.minX), y: Double(windowHeight - inWindow.maxY), width: Double(inWindow.width), height: Double(inWindow.height))
    }

    /// Whether `view` is a control a key-view loop must reach: any control but a label (a text field that is neither
    /// editable nor selectable), enabled or not.
    private static func control(of view: NSView) -> ControlState {
        guard let control = view as? NSControl else {
            return .notAControl
        }
        if let field = control as? NSTextField, !field.isEditable, !field.isSelectable {
            return .notAControl
        }
        return control.isEnabled ? .enabled : .disabled
    }

    /// The design region the system's own views stand for: the titlebar and toolbar, and table rows.
    private static func systemRegion(of view: NSView, className: String) -> DesignRegion? {
        if view is NSTableRowView {
            return .tableRow
        }
        if ["NSTitlebarView", "NSToolbarView", "NSTitlebarContainerView"].contains(className) {
            return .toolbar
        }
        return nil
    }

    /// Whether `view` is glass.
    private static func glass(of view: NSView) -> GlassKind {
        if let glass = view as? NSGlassEffectView {
            return .effectView(style: glass.style == .clear ? "clear" : "regular")
        }
        if view is NSGlassEffectContainerView {
            return .container
        }
        if let button = view as? NSButton, button.bezelStyle == .glass, button.isBordered {
            return .bezel
        }
        return .notGlass
    }

    /// The colours `view` resolved: its layer's background, border and shadow, the fills and strokes of its plain
    /// sublayers, and the colours of the AppKit controls that keep them as properties.
    private func colours(of view: NSView) -> [SidecarColour] {
        var colours: [SidecarColour] = []
        if let layer = view.layer {
            colours += Self.layerColours(of: layer)
            colours += Self.sublayerColours(of: layer, depth: Self.sublayerDepth)
        }
        let appearance = view.effectiveAppearance
        if let box = view as? NSBox, box.boxType == .custom, !box.isTransparent {
            colours += [Resolved.record(box.fillColor, slot: .fill, in: appearance), Resolved.record(box.borderColor, slot: .border, in: appearance)]
                .compactMap(\.self)
        }
        if let field = view as? NSTextField, field.drawsBackground, let background = field.backgroundColor {
            colours += [Resolved.record(background, slot: .background, in: appearance)].compactMap(\.self)
        }
        if let destructive = view as? NSButton, destructive.hasDestructiveAction, let tint = destructive.bezelColor ?? destructive.contentTintColor {
            colours += [Resolved.record(tint, slot: .tint, in: appearance, role: "destructive")].compactMap(\.self)
        } else if let tinted = view as? NSImageView, let tint = tinted.contentTintColor {
            colours += [Resolved.record(tint, slot: .tint, in: appearance)].compactMap(\.self)
        }
        if view is NSImageView, (view as? NSImageView)?.image.flatMap(SymbolNames.name(of:)) == nil, (view as? NSImageView)?.image != nil {
            colours = colours.map { SidecarColour(slot: $0.slot, colour: $0.colour, role: $0.role, source: .image) }
        }
        return colours
    }

    /// How deep under a view's layer the walk reads plain sublayers: a card's highlight sits in a clipping layer of
    /// its own (C30), one level below the card's layer.
    private static let sublayerDepth = 3

    /// The colours of `layer`'s plain sublayers (not another view's layer), shown ones only, `depth` levels down.
    private static func sublayerColours(of layer: CALayer, depth: Int) -> [SidecarColour] {
        guard depth > 0 else {
            return []
        }
        return (layer.sublayers ?? []).filter { !($0.delegate is NSView) && !$0.isHidden }.flatMap { sublayer in
            layerColours(of: sublayer) + sublayerColours(of: sublayer, depth: depth - 1)
        }
    }

    /// The colours a layer paints itself.
    private static func layerColours(of layer: CALayer) -> [SidecarColour] {
        var colours: [SidecarColour] = []
        if let background = layer.backgroundColor.flatMap(Resolved.srgb) {
            colours.append(SidecarColour(slot: .background, colour: background, role: nil, source: .colour))
        }
        if layer.borderWidth > 0, let border = layer.borderColor.flatMap(Resolved.srgb) {
            colours.append(SidecarColour(slot: .border, colour: border, role: nil, source: .colour))
        }
        if layer.shadowOpacity > 0, let shadow = layer.shadowColor.flatMap(Resolved.srgb) {
            colours.append(SidecarColour(slot: .shadow, colour: shadow, role: nil, source: .colour))
        }
        if let shape = layer as? CAShapeLayer {
            if let fill = shape.fillColor.flatMap(Resolved.srgb) {
                colours.append(SidecarColour(slot: .fill, colour: fill, role: nil, source: .colour))
            }
            if shape.lineWidth > 0, let stroke = shape.strokeColor.flatMap(Resolved.srgb) {
                colours.append(SidecarColour(slot: .border, colour: stroke, role: nil, source: .colour))
            }
        }
        if let gradient = layer as? CAGradientLayer {
            for case let stop as CGColor in gradient.colors ?? [] {
                if let colour = Resolved.srgb(stop) {
                    colours.append(SidecarColour(slot: .fill, colour: colour, role: nil, source: .colour))
                }
            }
        }
        if layer.contents != nil, !(layer.delegate is NSView) {
            return colours.map { SidecarColour(slot: $0.slot, colour: $0.colour, role: $0.role, source: .image) }
        }
        return colours
    }

    /// The text runs `view` draws.
    private func textRuns(of view: NSView) -> [SidecarTextRun] {
        let appearance = view.effectiveAppearance
        if let field = view as? NSTextField {
            let rect = field.cell?.titleRect(forBounds: field.bounds) ?? field.bounds
            return runs(of: field.attributedStringValue, defaultFont: field.font, defaultColour: field.textColor ?? .labelColor, frame: windowRect(of: rect, in: field), appearance: appearance)
        }
        if let button = view as? NSButton, !button.title.isEmpty, Self.drawsTitle(button) {
            let rect = button.cell?.titleRect(forBounds: button.bounds) ?? button.bounds
            return runs(
                of: button.attributedTitle, defaultFont: button.font, defaultColour: button.contentTintColor ?? .controlTextColor,
                frame: windowRect(of: rect, in: button), appearance: appearance)
        }
        if let row = view as? RowTextView {
            return row.shownLines.compactMap { line in
                guard !line.text.isEmpty, let resolved = Resolved.record(line.style.color, slot: .fill, in: appearance) else {
                    return nil
                }
                let font = line.font
                return SidecarTextRun(
                    text: line.text, font: font.fontName, size: Double(font.pointSize), weight: Self.weight(of: font), ink: .declared(resolved.colour),
                    colourRole: resolved.role, frame: windowRect(of: line.frame, in: row))
            }
        }
        if let message = view as? MessageTextView, let prepared = message.text {
            return runs(of: prepared.attributedString, defaultFont: nil, defaultColour: .black, frame: windowRect(of: message.bounds, in: message), appearance: appearance)
        }
        if let text = view as? NSTextView {
            return runs(of: text.attributedString(), defaultFont: text.font, defaultColour: text.textColor ?? .textColor, frame: windowRect(of: text.visibleRect, in: text), appearance: appearance)
        }
        var layerRuns: [SidecarTextRun] = []
        for case let textLayer as CATextLayer in view.layer?.sublayers ?? [] {
            guard let string = (textLayer.string as? String) ?? (textLayer.string as? NSAttributedString)?.string, !string.isEmpty,
                let colour = textLayer.foregroundColor.flatMap(Resolved.srgb)
            else {
                continue
            }
            let frame = windowRect(of: view.convertFromLayer(textLayer.frame), in: view)
            layerRuns.append(
                SidecarTextRun(
                    text: string, font: (textLayer.font as? NSFont)?.fontName ?? "", size: Double(textLayer.fontSize), weight: 0, ink: .declared(colour),
                    colourRole: nil, frame: frame))
        }
        return layerRuns
    }

    /// Whether `button` draws its title: an image-only button (a toolbar glyph whose title AppKit keeps as "Button") and
    /// the window's frame buttons draw none, so their titles are no text runs.
    private static func drawsTitle(_ button: NSButton) -> Bool {
        button.imagePosition != .imageOnly && !NSStringFromClass(type(of: button)).hasPrefix("_NSTheme")
    }

    /// The runs of `string`, each with its font and resolved colour, all placed at `frame`.
    private func runs(of string: NSAttributedString, defaultFont: NSFont?, defaultColour: NSColor, frame: DesignRect, appearance: NSAppearance) -> [SidecarTextRun] {
        let fallbackFont = defaultFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return string.displayRuns.compactMap { run in
            let font = run.font ?? fallbackFont
            guard !run.text.isEmpty else {
                return nil
            }
            // Message text draws every run in the context's fill and sets the fill to a run's own colour (a link, a
            // mention) when it names one, so a named colour wins over the context flag.
            if run.colourFromContext, run.coreTextColour == nil {
                return SidecarTextRun(
                    text: run.text, font: font.fontName, size: Double(font.pointSize), weight: Self.weight(of: font), ink: .context, colourRole: nil, frame: frame)
            }
            let colour = run.colour ?? run.coreTextColour.flatMap { NSColor(cgColor: $0) } ?? defaultColour
            guard let resolved = Resolved.record(colour, slot: .fill, in: appearance) else {
                return nil
            }
            return SidecarTextRun(
                text: run.text, font: font.fontName, size: Double(font.pointSize), weight: Self.weight(of: font), ink: .declared(resolved.colour),
                colourRole: resolved.role, frame: frame)
        }
    }

    /// The SF Symbols `view` shows.
    private func symbols(of view: NSView) -> [SidecarSymbol] {
        let appearance = view.effectiveAppearance
        let image: NSImage?
        let tint: NSColor?
        switch view {
        case let imageView as NSImageView:
            image = imageView.image
            tint = imageView.contentTintColor
        case let button as NSButton:
            image = button.image
            tint = button.contentTintColor
        default:
            image = nil
            tint = nil
        }
        guard let image, let name = SymbolNames.name(of: image) else {
            return []
        }
        let exists: SymbolPresence = NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? .missing : .present
        let recorded = (tint ?? (image.isTemplate ? NSColor.labelColor : nil)).flatMap { Resolved.record($0, slot: .tint, in: appearance) }
        return [SidecarSymbol(name: name, exists: exists, frame: windowRect(of: view.bounds, in: view), colour: recorded?.colour, colourRole: recorded?.role)]
    }

    /// The accessibility element `view` is, when it is one: the view itself, or for a control its cell, which carries
    /// the control's role while the control forwards its label and actions to it.
    private static func accessibility(of view: NSView) -> SidecarAccessibility? {
        let cell = (view as? NSControl)?.cell
        let element = view.isAccessibilityElement() || (cell?.isAccessibilityElement() ?? false)
        let ownRole = view.accessibilityRole().flatMap { $0 == .unknown ? nil : $0 }
        guard element, let role = ownRole ?? cell?.accessibilityRole() else {
            return nil
        }
        let label = view.accessibilityLabel().flatMap { $0.isEmpty ? nil : $0 }
        return SidecarAccessibility(role: role.rawValue, label: label, actions: (view.accessibilityCustomActions() ?? []).map(\.name))
    }

    /// A font's weight trait, -1 to 1.
    private static func weight(of font: NSFont) -> Double {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return Double((traits?[.weight] as? CGFloat) ?? (traits?[.weight] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0)
    }

    /// A visited view and its record.
    private struct Partial {
        /// The view.
        let view: NSView
        /// Its record without its next key view.
        let record: SidecarView
    }
}

/// Colours resolved into sRGB.
@MainActor
enum Resolved {
    /// `colour` resolved in `appearance` and converted to sRGB, with its role when it is a named system or Fabric
    /// colour; `nil` for a pattern colour, which has no single value.
    static func record(_ colour: NSColor, slot: ColourSlot, in appearance: NSAppearance, role: String? = nil) -> SidecarColour? {
        var converted: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            converted = colour.usingColorSpace(.sRGB)
        }
        guard let converted else {
            return nil
        }
        let name = role ?? (colour.type == .catalog ? colour.colorNameComponent : nil)
        return SidecarColour(
            slot: slot,
            colour: SRGBColour(
                red: Double(converted.redComponent), green: Double(converted.greenComponent), blue: Double(converted.blueComponent),
                alpha: Double(converted.alphaComponent)), role: name, source: .colour)
    }

    /// A layer colour in sRGB, or `nil` when it cannot be converted.
    static func srgb(_ colour: CGColor) -> SRGBColour? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let converted = colour.converted(to: space, intent: .defaultIntent, options: nil),
            let components = converted.components, components.count >= 3
        else {
            return nil
        }
        return SRGBColour(
            red: Double(components[0]), green: Double(components[1]), blue: Double(components[2]),
            alpha: Double(components.count >= 4 ? components[3] : 1))
    }
}

/// Where a view class comes from: a framework under `/System`, or the app's own code (DESIGN.md 5.5
/// `CustomViewAudit`).
enum ClassOrigin {
    /// The origin of `type`.
    static func of(_ type: AnyClass) -> ViewOrigin {
        let name = NSStringFromClass(type)
        if let module = swiftModule(of: name) {
            if module == "SwiftUI" || module == "AppKit" {
                return .system(framework: module)
            }
            let bundle = Bundle(for: type)
            return bundle.bundlePath.hasPrefix("/System/") ? .system(framework: framework(of: bundle)) : .app(module: module)
        }
        let bundle = Bundle(for: type)
        return bundle.bundlePath.hasPrefix("/System/") || name.hasPrefix("NS") || name.hasPrefix("_NS")
            ? .system(framework: framework(of: bundle)) : .app(module: "ObjC")
    }

    /// The Swift module of a class name: the prefix of `Module.Class`, or the module of a mangled `_TtC…`/`_TtGC…`
    /// name; `nil` for an Objective-C name.
    static func swiftModule(of name: String) -> String? {
        for prefix in ["_TtGC", "_TtC"] where name.hasPrefix(prefix) {
            let rest = name.dropFirst(prefix.utf8.count)
            let digits = rest.prefix { $0.isNumber }
            guard let length = Int(digits), length > 0 else {
                return nil
            }
            return String(rest.dropFirst(digits.count).prefix(length))
        }
        guard let dot = name.firstIndex(of: "."), !name.hasPrefix("_") else {
            return nil
        }
        return String(name[..<dot])
    }

    /// The framework name of a system bundle (`AppKit`).
    private static func framework(of bundle: Bundle) -> String {
        bundle.bundleURL.deletingPathExtension().lastPathComponent
    }
}

/// SF Symbol names of images. AppKit has no public accessor for an image's symbol name, so the name is read from
/// the image's description, which on this SDK names the symbol; images that are no symbol give `nil`.
enum SymbolNames {
    /// The symbol `image` draws, or `nil`.
    static func name(of image: NSImage) -> String? {
        let text = String(describing: image)
        for marker in ["symbol = ", "Symbol=", "symbol=", "symbolName=", "name="] {
            guard let range = text.range(of: marker) else {
                continue
            }
            let tail = text[range.upperBound...].drop { $0 == "\"" || $0 == "'" }
            let name = tail.prefix { !($0 == " " || $0 == "," || $0 == ">" || $0 == "\"" || $0 == "'" || $0 == ")" || $0 == "\n") }
            if !name.isEmpty, name.contains(".") || NSImage(systemSymbolName: String(name), accessibilityDescription: nil) != nil {
                return String(name)
            }
        }
        return nil
    }
}

/// Text laid out with Core Text can supply ink outside the AppKit attribute scope.
private extension DisplayRun {
    /// Core Text can set the colour independently of AppKit.
    var coreTextColour: CGColor? {
        guard let value = attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)],
              CFGetTypeID(value as CFTypeRef) == CGColor.typeID else { return nil }
        return (value as! CGColor)
    }
    /// Whether Core Text uses the drawing context's foreground ink.
    var colourFromContext: Bool {
        attributes[NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)] != nil
    }
}
