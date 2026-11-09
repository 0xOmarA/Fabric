package import FabricJSON

/// Sidecars in JSON, the file written next to each PNG.
extension RenderSidecar: JSONCodable {
    /// Reads a sidecar.
    package init(json: JSONView) throws(JSONDecodingError) {
        render = try json.decode(RenderKey.self, at: "render")
        set = try DesignJSON.enumeration(RenderSet.self, at: "set", of: json)
        scale = try json.decode(Int.self, at: "scale")
        displayOptions = try json.decode(DesignDisplayOptions.self, at: "displayOptions")
        transcriptTextSize = try DesignJSON.decimal(at: "transcriptTextSize", of: json)
        media = try DesignJSON.enumeration(MediaReadiness.self, at: "media", of: json)
        views = try DesignJSON.array(SidecarView.self, at: "views", of: json)
        menus = try DesignJSON.array(SidecarMenu.self, at: "menus", of: json)
        initialKeyView = try json.decodeIfPresent(Int.self, at: "initialKeyView")
        keyState = try DesignJSON.enumeration(DesignKeyState.self, at: "keyState", of: json)
        scrollEdges = try DesignJSON.array(SidecarScrollEdge.self, at: "scrollEdges", of: json)
        field = try json.decodeIfPresent(SidecarField.self, at: "field")
        toolbarTints = try DesignJSON.array(SidecarToolbarTint.self, at: "toolbarTints", of: json)
        drawnText = json["drawnText"] == nil ? [] : try DesignJSON.array(SidecarDrawnText.self, at: "drawnText", of: json)
    }

    /// Writes the sidecar.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("render", render.jsonValue()), DesignJSON.member("set", .string(set.rawValue)),
            DesignJSON.member("scale", .number(JSONNumber(scale))), DesignJSON.member("displayOptions", displayOptions.jsonValue()),
            DesignJSON.member("transcriptTextSize", DesignJSON.decimal(transcriptTextSize)), DesignJSON.member("media", .string(media.rawValue)),
            DesignJSON.member("views", DesignJSON.array(views)), DesignJSON.member("menus", DesignJSON.array(menus)),
            DesignJSON.member("initialKeyView", ifPresent: initialKeyView.map { .number(JSONNumber($0)) }),
            DesignJSON.member("keyState", .string(keyState.rawValue)), DesignJSON.member("scrollEdges", DesignJSON.array(scrollEdges)),
            DesignJSON.member("field", ifPresent: field?.jsonValue()), DesignJSON.member("toolbarTints", DesignJSON.array(toolbarTints)),
            DesignJSON.member("drawnText", DesignJSON.array(drawnText)),
        ])
    }
}

/// View records in JSON; absent optional facts are left out.
extension SidecarView: JSONCodable {
    /// Reads a view record.
    package init(json: JSONView) throws(JSONDecodingError) {
        id = try json.decode(Int.self, at: "id")
        parent = try json.decodeIfPresent(Int.self, at: "parent")
        className = try json.decode(String.self, at: "class")
        origin = try json.decode(ViewOrigin.self, at: "origin")
        identifier = try json.decodeIfPresent(String.self, at: "identifier")
        region = json["region"] == nil ? nil : try DesignJSON.enumeration(DesignRegion.self, at: "region", of: json)
        frame = try json.decode(DesignRect.self, at: "frame")
        visibility = try DesignJSON.enumeration(ViewVisibility.self, at: "visibility", of: json)
        alpha = try DesignJSON.decimal(at: "alpha", of: json)
        glass = try json.decode(GlassKind.self, at: "glass")
        colours = try DesignJSON.array(SidecarColour.self, at: "colours", of: json)
        textRuns = try DesignJSON.array(SidecarTextRun.self, at: "textRuns", of: json)
        symbols = try DesignJSON.array(SidecarSymbol.self, at: "symbols", of: json)
        accessibility = try json.decodeIfPresent(SidecarAccessibility.self, at: "accessibility")
        nextKeyView = try json.decodeIfPresent(Int.self, at: "nextKeyView")
        control = try DesignJSON.enumeration(ControlState.self, at: "control", of: json)
        bubble = try json.decodeIfPresent(SidecarBubble.self, at: "bubble")
        glassFacts = try json.decodeIfPresent(SidecarGlassFacts.self, at: "glassFacts")
        layer = try json.decode(SidecarLayerFacts.self, at: "layer")
        row = json["row"] == nil ? .notARow : try DesignJSON.enumeration(RowSelection.self, at: "row", of: json)
    }

    /// Writes the view record.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("id", .number(JSONNumber(id))), DesignJSON.member("parent", ifPresent: parent.map { .number(JSONNumber($0)) }),
            DesignJSON.member("class", .string(className)), DesignJSON.member("origin", origin.jsonValue()),
            DesignJSON.member("identifier", ifPresent: identifier.map(JSONValue.string)),
            DesignJSON.member("region", ifPresent: region.map { .string($0.rawValue) }), DesignJSON.member("frame", frame.jsonValue()),
            DesignJSON.member("visibility", .string(visibility.rawValue)), DesignJSON.member("alpha", DesignJSON.decimal(alpha)),
            DesignJSON.member("glass", glass.jsonValue()), DesignJSON.member("colours", DesignJSON.array(colours)),
            DesignJSON.member("textRuns", DesignJSON.array(textRuns)), DesignJSON.member("symbols", DesignJSON.array(symbols)),
            DesignJSON.member("accessibility", ifPresent: accessibility?.jsonValue()),
            DesignJSON.member("nextKeyView", ifPresent: nextKeyView.map { .number(JSONNumber($0)) }),
            DesignJSON.member("control", .string(control.rawValue)), DesignJSON.member("bubble", ifPresent: bubble?.jsonValue()),
            DesignJSON.member("glassFacts", ifPresent: glassFacts?.jsonValue()), DesignJSON.member("layer", layer.jsonValue()),
            DesignJSON.member("row", ifPresent: row == .notARow ? nil : .string(row.rawValue)),
        ])
    }
}

/// Origins in JSON: `{"system":"AppKit"}` or `{"app":"FabricUI"}`.
extension ViewOrigin: JSONCodable {
    /// Reads an origin.
    package init(json: JSONView) throws(JSONDecodingError) {
        if let framework = try json.decodeIfPresent(String.self, at: "system") {
            self = .system(framework: framework)
        } else {
            self = .app(module: try json.decode(String.self, at: "app"))
        }
    }

    /// Writes the origin.
    package func jsonValue() -> JSONValue {
        switch self {
        case .system(let framework): ["system": .string(framework)]
        case .app(let module): ["app": .string(module)]
        }
    }
}

/// Glass in JSON: `{"kind":"none"}`, `{"kind":"effect-view","style":"regular"}`, `{"kind":"container"}` or
/// `{"kind":"bezel"}`.
extension GlassKind: JSONCodable {
    /// Reads a glass kind.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "kind") {
        case "none": self = .notGlass
        case "effect-view": self = .effectView(style: try json.decode(String.self, at: "style"))
        case "container": self = .container
        case "bezel": self = .bezel
        default: throw JSONDecodingError(path: [.key("kind")], failure: .constraint(JSONConstraintViolation(rule: "design.glass")))
        }
    }

    /// Writes the glass kind.
    package func jsonValue() -> JSONValue {
        switch self {
        case .notGlass: ["kind": "none"]
        case .effectView(let style): ["kind": "effect-view", "style": .string(style)]
        case .container: ["kind": "container"]
        case .bezel: ["kind": "bezel"]
        }
    }
}

/// Colour records in JSON.
extension SidecarColour: JSONCodable {
    /// Reads a colour record.
    package init(json: JSONView) throws(JSONDecodingError) {
        slot = try DesignJSON.enumeration(ColourSlot.self, at: "slot", of: json)
        colour = try json.decode(SRGBColour.self, at: "colour")
        role = try json.decodeIfPresent(String.self, at: "role")
        source = try DesignJSON.enumeration(ColourSource.self, at: "source", of: json)
    }

    /// Writes the colour record.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("slot", .string(slot.rawValue)), DesignJSON.member("colour", colour.jsonValue()),
            DesignJSON.member("role", ifPresent: role.map(JSONValue.string)), DesignJSON.member("source", .string(source.rawValue)),
        ])
    }
}

/// Text runs in JSON.
extension SidecarTextRun: JSONCodable {
    /// Reads a run.
    package init(json: JSONView) throws(JSONDecodingError) {
        text = try json.decode(String.self, at: "text")
        font = try json.decode(String.self, at: "font")
        size = try DesignJSON.decimal(at: "size", of: json)
        weight = try DesignJSON.decimal(at: "weight", of: json)
        ink = json["colour"] == nil ? .context : .declared(try json.decode(SRGBColour.self, at: "colour"))
        colourRole = try json.decodeIfPresent(String.self, at: "colourRole")
        frame = try json.decode(DesignRect.self, at: "frame")
    }

    /// Writes the run.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("text", .string(text)), DesignJSON.member("font", .string(font)), DesignJSON.member("size", DesignJSON.decimal(size)),
            DesignJSON.member("weight", DesignJSON.decimal(weight)), DesignJSON.member("colour", ifPresent: ink.declared?.jsonValue()),
            DesignJSON.member("colourRole", ifPresent: colourRole.map(JSONValue.string)), DesignJSON.member("frame", frame.jsonValue()),
        ])
    }
}

/// Symbol records in JSON.
extension SidecarSymbol: JSONCodable {
    /// Reads a symbol record.
    package init(json: JSONView) throws(JSONDecodingError) {
        name = try json.decode(String.self, at: "name")
        exists = try DesignJSON.enumeration(SymbolPresence.self, at: "exists", of: json)
        frame = try json.decode(DesignRect.self, at: "frame")
        colour = try json.decodeIfPresent(SRGBColour.self, at: "colour")
        colourRole = try json.decodeIfPresent(String.self, at: "colourRole")
    }

    /// Writes the symbol record.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("name", .string(name)), DesignJSON.member("exists", .string(exists.rawValue)), DesignJSON.member("frame", frame.jsonValue()),
            DesignJSON.member("colour", ifPresent: colour?.jsonValue()), DesignJSON.member("colourRole", ifPresent: colourRole.map { .string($0) }),
        ])
    }
}

/// Accessibility elements in JSON.
extension SidecarAccessibility: JSONCodable {
    /// Reads an element.
    package init(json: JSONView) throws(JSONDecodingError) {
        role = try json.decode(String.self, at: "role")
        label = try json.decodeIfPresent(String.self, at: "label")
        actions = try json.decode([String].self, at: "actions")
    }

    /// Writes the element.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("role", .string(role)), DesignJSON.member("label", ifPresent: label.map(JSONValue.string)),
            DesignJSON.member("actions", DesignJSON.array(actions)),
        ])
    }
}

/// Drawn texts in JSON.
extension SidecarDrawnText: JSONCodable {
    /// Reads a text.
    package init(json: JSONView) throws(JSONDecodingError) {
        text = try json.decode(String.self, at: "text")
        role = try json.decode(String.self, at: "role")
        frame = try json.decode(DesignRect.self, at: "frame")
    }

    /// Writes the text.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([DesignJSON.member("text", .string(text)), DesignJSON.member("role", .string(role)), DesignJSON.member("frame", frame.jsonValue())])
    }
}

/// Bubble facts in JSON.
extension SidecarBubble: JSONCodable {
    /// Reads bubble facts.
    package init(json: JSONView) throws(JSONDecodingError) {
        runPosition = try DesignJSON.enumeration(RunPosition.self, at: "runPosition", of: json)
        tail = try DesignJSON.enumeration(BubbleTail.self, at: "tail", of: json)
        fillStops = try DesignJSON.array(SRGBColour.self, at: "fillStops", of: json)
    }

    /// Writes bubble facts.
    package func jsonValue() -> JSONValue {
        ["runPosition": .string(runPosition.rawValue), "tail": .string(tail.rawValue), "fillStops": DesignJSON.array(fillStops)]
    }
}

/// Menus in JSON.
extension SidecarMenu: JSONCodable {
    /// Reads a menu.
    package init(json: JSONView) throws(JSONDecodingError) {
        title = try json.decode(String.self, at: "title")
        items = try DesignJSON.array(SidecarMenuItem.self, at: "items", of: json)
    }

    /// Writes the menu.
    package func jsonValue() -> JSONValue {
        ["title": .string(title), "items": DesignJSON.array(items)]
    }
}

/// Menu items in JSON.
extension SidecarMenuItem: JSONCodable {
    /// Reads an item.
    package init(json: JSONView) throws(JSONDecodingError) {
        title = try json.decode(String.self, at: "title")
        key = try json.decodeIfPresent(String.self, at: "key")
        enabled = try DesignJSON.enumeration(MenuItemState.self, at: "enabled", of: json)
        symbol = try json.decodeIfPresent(String.self, at: "symbol")
        submenu = try DesignJSON.array(SidecarMenu.self, at: "submenu", of: json)
    }

    /// Writes the item.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("title", .string(title)), DesignJSON.member("key", ifPresent: key.map(JSONValue.string)),
            DesignJSON.member("enabled", .string(enabled.rawValue)), DesignJSON.member("symbol", ifPresent: symbol.map(JSONValue.string)),
            DesignJSON.member("submenu", DesignJSON.array(submenu)),
        ])
    }
}
