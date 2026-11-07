package import FabricJSON

/// The facts of one glass element that revision 3's audits read (DESIGN.md 5.4 step 6, 2.9.2, 2.9.7): its corner
/// radius, the container that groups it, whether its effect is interactive, the tint colour Fabric must never set, and,
/// for a glass bezel, its tint prominence and the role of its bezel colour.
///
/// A glass effect view, a glass container and a glass bezel each carry one; a view that is not glass carries none.
package struct SidecarGlassFacts: Sendable, Equatable {
    /// The corner radius in points (`NSGlassEffectView.cornerRadius`; a bezel's is its shape's, 0 when the system
    /// draws it).
    package let cornerRadius: Double
    /// The sidecar index of the nearest `NSGlassEffectContainerView` around the element, or `nil` when none groups it.
    package let container: Int?
    /// Whether the glass responds to the pointer (`effectIsInteractive`).
    package let interactivity: GlassInteractivity
    /// `NSGlassEffectView.tintColor`, which Fabric never sets (2.9.7 rule 5), or `nil`.
    package let tintColour: SRGBColour?
    /// The tint prominence of a glass bezel (`NSButton.tintProminence`); `.none` for effect views and containers.
    package let tintProminence: GlassTintProminence
    /// The colour role of a glass bezel's `bezelColor`, or `nil` when it has none or the colour names no role.
    package let bezelRole: String?
    /// How many subviews the element holds beside its `contentView` (2.9.7 rule 3 allows none).
    package let subviewsBesideContent: Int

    /// Glass facts from their parts.
    package init(
        cornerRadius: Double, container: Int?, interactivity: GlassInteractivity, tintColour: SRGBColour? = nil,
        tintProminence: GlassTintProminence = .none, bezelRole: String? = nil, subviewsBesideContent: Int = 0
    ) {
        self.cornerRadius = DesignJSON.hundredths(cornerRadius)
        self.container = container
        self.interactivity = interactivity
        self.tintColour = tintColour
        self.tintProminence = tintProminence
        self.bezelRole = bezelRole
        self.subviewsBesideContent = subviewsBesideContent
    }

    /// Whether the element is tinted: a bezel at a prominence other than `.none` (the automatic prominence of a bezel
    /// with a bezel colour tints it), or an effect view with a tint colour.
    package var isTinted: Bool {
        switch tintProminence {
        case .primary, .secondary: true
        case .automatic: bezelRole != nil
        case .none: tintColour != nil
        }
    }
}

/// Whether a glass element's effect responds to interaction (`effectIsInteractive`).
package enum GlassInteractivity: String, Sendable, Equatable {
    /// It responds.
    case interactive
    /// It does not.
    case passive
}

/// AppKit's `NSTintProminence`, as the sidecar records it.
package enum GlassTintProminence: String, Sendable, Equatable {
    /// The system decides.
    case automatic
    /// No tint.
    case none
    /// The primary tint.
    case primary
    /// The secondary tint.
    case secondary
}

/// What a view's layer adds on top of its colours that `MaterialAudit` reads (DESIGN.md 2.9.5, 2.9.7 rules 5 and 12):
/// shadows, borders and filters, whether the view asks for vibrancy, and whether it is a visual effect view.
package struct SidecarLayerFacts: Sendable, Equatable {
    /// The effects the view's layer carries, in `LayerEffect` order.
    package let effects: [LayerEffect]
    /// The view's `allowsVibrancy`.
    package let vibrancy: VibrancyAnswer
    /// Whether the view is an `NSVisualEffectView`.
    package let material: ViewMaterial
    /// The layer's corner radius in points when it rounds its corners, which the geometry check reads (2.4's radii);
    /// absent for a square layer or a view without one.
    package let cornerRadius: Double?

    /// Layer facts from their parts; the effects are kept in their declared order, once each.
    package init(effects: [LayerEffect], vibrancy: VibrancyAnswer, material: ViewMaterial, cornerRadius: Double? = nil) {
        self.effects = LayerEffect.allCases.filter(effects.contains)
        self.vibrancy = vibrancy
        self.material = material
        self.cornerRadius = cornerRadius
    }

    /// A layer with no effect, no vibrancy and no material: what most views are.
    package static let plain = SidecarLayerFacts(effects: [], vibrancy: .refused, material: .none)
}

/// One effect a layer carries.
package enum LayerEffect: String, Sendable, Equatable, CaseIterable {
    /// A shadow (`shadowOpacity` above 0 with a colour).
    case shadow
    /// A border (`borderWidth` above 0).
    case border
    /// `backgroundFilters`.
    case backgroundFilters = "background-filters"
    /// A `compositingFilter`.
    case compositingFilter = "compositing-filter"
}

/// A view's answer to `allowsVibrancy`.
package enum VibrancyAnswer: String, Sendable, Equatable {
    /// `true`.
    case allows
    /// `false`.
    case refused
}

/// Whether a view is a system material.
package enum ViewMaterial: String, Sendable, Equatable {
    /// Not a material.
    case none
    /// An `NSVisualEffectView` or a subclass of it.
    case visualEffectView = "visual-effect-view"
}

/// The live scroll edge effect style of one accessory above or below a scroll view (DESIGN.md 2.9.8), read before the
/// render forces the hard style (5.4's artefacts), so `ScrollEdgeAudit` judges what the screen shows.
package struct SidecarScrollEdge: Sendable, Equatable {
    /// The sidecar index of the accessory's view, when it lies in the walked tree.
    package let view: Int?
    /// The design region the accessory's view names.
    package let region: DesignRegion?
    /// The accessory's class (`NSSplitViewItemAccessoryViewController`, `NSTitlebarAccessoryViewController`).
    package let accessory: String
    /// The live `preferredScrollEdgeEffectStyle`.
    package let style: ScrollEdgeStyle

    /// A record from its parts.
    package init(view: Int?, region: DesignRegion?, accessory: String, style: ScrollEdgeStyle) {
        self.view = view
        self.region = region
        self.accessory = accessory
        self.style = style
    }
}

/// AppKit's `NSScrollEdgeEffectStyle` values.
package enum ScrollEdgeStyle: String, Sendable, Equatable {
    /// `automaticStyle`.
    case automatic
    /// `softStyle`.
    case soft
    /// `hardStyle`.
    case hard
}

/// The window's field and list wash as the render drew them (DESIGN.md 5.4 step 6, 2.9.4): the theme, how many glows
/// it laid over the base and whether the inactive veil was on.
package struct SidecarField: Sendable, Equatable {
    /// The theme's name (`Aubergine`).
    package let theme: String
    /// The glows (lifts) drawn; none for the flat form.
    package let glows: Int
    /// Whether the inactive veil covered the field.
    package let veil: FieldVeil

    /// Field facts from their parts.
    package init(theme: String, glows: Int, veil: FieldVeil) {
        self.theme = theme
        self.glows = glows
        self.veil = veil
    }
}

/// Whether the field's inactive veil is drawn.
package enum FieldVeil: String, Sendable, Equatable {
    /// The window is key: no veil.
    case off
    /// The window is not key: `fieldInactiveVeil`.
    case on
}

/// Whether the rendered window is the key window (DESIGN.md 5.3 set I renders it not key).
package enum DesignKeyState: String, Sendable, Equatable {
    /// Key.
    case key
    /// Not key.
    case notKey = "not-key"
}

/// A toolbar item drawn with the toolbar's `.prominent` style (2.9.2: the in-call item is the toolbar area's one
/// tint).
package struct SidecarToolbarTint: Sendable, Equatable {
    /// The item's identifier.
    package let item: String
    /// The role of its `backgroundTintColor`, or `nil`.
    package let role: String?

    /// A tinted item.
    package init(item: String, role: String?) {
        self.item = item
        self.role = role
    }
}

extension SidecarGlassFacts: JSONCodable {
    /// Reads glass facts.
    package init(json: JSONView) throws(JSONDecodingError) {
        cornerRadius = try DesignJSON.decimal(at: "cornerRadius", of: json)
        container = try json.decodeIfPresent(Int.self, at: "container")
        interactivity = try DesignJSON.enumeration(GlassInteractivity.self, at: "interactivity", of: json)
        tintColour = try json.decodeIfPresent(SRGBColour.self, at: "tintColour")
        tintProminence = try DesignJSON.enumeration(GlassTintProminence.self, at: "tintProminence", of: json)
        bezelRole = try json.decodeIfPresent(String.self, at: "bezelRole")
        subviewsBesideContent = try json.decode(Int.self, at: "subviewsBesideContent")
    }

    /// Writes glass facts.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("cornerRadius", DesignJSON.decimal(cornerRadius)),
            DesignJSON.member("container", ifPresent: container.map { .number(JSONNumber($0)) }),
            DesignJSON.member("interactivity", .string(interactivity.rawValue)), DesignJSON.member("tintColour", ifPresent: tintColour?.jsonValue()),
            DesignJSON.member("tintProminence", .string(tintProminence.rawValue)), DesignJSON.member("bezelRole", ifPresent: bezelRole.map(JSONValue.string)),
            DesignJSON.member("subviewsBesideContent", .number(JSONNumber(subviewsBesideContent))),
        ])
    }
}

extension SidecarLayerFacts: JSONCodable {
    /// Reads layer facts.
    package init(json: JSONView) throws(JSONDecodingError) {
        let names = try json.decode([String].self, at: "effects")
        var effects: [LayerEffect] = []
        for name in names {
            guard let effect = LayerEffect(rawValue: name) else {
                throw JSONDecodingError(path: [.key("effects")], failure: .constraint(JSONConstraintViolation(rule: "design.effects")))
            }
            effects.append(effect)
        }
        self.init(
            effects: effects, vibrancy: try DesignJSON.enumeration(VibrancyAnswer.self, at: "vibrancy", of: json),
            material: try DesignJSON.enumeration(ViewMaterial.self, at: "material", of: json), cornerRadius: try DesignJSON.decimalIfPresent(at: "cornerRadius", of: json))
    }

    /// Writes layer facts.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("effects", .array(effects.map { .string($0.rawValue) })), DesignJSON.member("vibrancy", .string(vibrancy.rawValue)),
            DesignJSON.member("material", .string(material.rawValue)), DesignJSON.member("cornerRadius", ifPresent: cornerRadius.map(DesignJSON.decimal)),
        ])
    }
}

extension SidecarScrollEdge: JSONCodable {
    /// Reads a scroll edge.
    package init(json: JSONView) throws(JSONDecodingError) {
        view = try json.decodeIfPresent(Int.self, at: "view")
        region = json["region"] == nil ? nil : try DesignJSON.enumeration(DesignRegion.self, at: "region", of: json)
        accessory = try json.decode(String.self, at: "accessory")
        style = try DesignJSON.enumeration(ScrollEdgeStyle.self, at: "style", of: json)
    }

    /// Writes a scroll edge.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("view", ifPresent: view.map { .number(JSONNumber($0)) }), DesignJSON.member("region", ifPresent: region.map { .string($0.rawValue) }),
            DesignJSON.member("accessory", .string(accessory)), DesignJSON.member("style", .string(style.rawValue)),
        ])
    }
}

extension SidecarField: JSONCodable {
    /// Reads field facts.
    package init(json: JSONView) throws(JSONDecodingError) {
        theme = try json.decode(String.self, at: "theme")
        glows = try json.decode(Int.self, at: "glows")
        veil = try DesignJSON.enumeration(FieldVeil.self, at: "veil", of: json)
    }

    /// Writes field facts.
    package func jsonValue() -> JSONValue {
        ["theme": .string(theme), "glows": .number(JSONNumber(glows)), "veil": .string(veil.rawValue)]
    }
}

extension SidecarToolbarTint: JSONCodable {
    /// Reads a tinted toolbar item.
    package init(json: JSONView) throws(JSONDecodingError) {
        item = try json.decode(String.self, at: "item")
        role = try json.decodeIfPresent(String.self, at: "role")
    }

    /// Writes a tinted toolbar item.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([DesignJSON.member("item", .string(item)), DesignJSON.member("role", ifPresent: role.map(JSONValue.string))])
    }
}
