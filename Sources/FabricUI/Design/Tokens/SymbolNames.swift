/// System and custom symbols used in Fabric.
nonisolated package enum SymbolName: String, CaseIterable, Sendable {
    /// 2.8: Back, Forward.
    case arrowLeft = "arrow.left"
    /// 2.8: Back, Forward.
    case arrowRight = "arrow.right"
    /// 2.8: Chevrons.
    case chevronLeft = "chevron.left"
    /// 2.8: Chevrons.
    case chevronRight = "chevron.right"
    /// A calendar's previous year.
    case chevronLeft2 = "chevron.left.2"
    /// A calendar's next year.
    case chevronRight2 = "chevron.right.2"
    /// 2.8: Search.
    case magnifyingglass = "magnifyingglass"
    /// 2.8: Clear search.
    case xmarkCircleFill = "xmark.circle.fill"
    /// 2.8: Help.
    case questionmarkCircle = "questionmark.circle"
    /// 2.8: Rail DMs.
    case bubbleLeftAndBubbleRight = "bubble.left.and.bubble.right"
    /// 2.8: the "@" of count pills, marks and the Mention tool.
    case at = "at"
    /// 2.8: Rail Mentions, at rest.
    case atCircle = "at.circle"
    /// 2.8: Rail Mentions, selected.
    case atCircleFill = "at.circle.fill"
    /// 2.8: Create.
    case plus = "plus"
    /// 2.8: Filter, New Message.
    case line3HorizontalDecrease = "line.3.horizontal.decrease"
    /// 2.8: Filter, New Message.
    case line3HorizontalDecreaseCircleFill = "line.3.horizontal.decrease.circle.fill"
    /// 2.8: Filter, New Message.
    case squareAndPencil = "square.and.pencil"
    /// 2.8: Chevrons.
    case chevronDown = "chevron.down"
    /// 2.8: Favourites.
    case star = "star"
    /// 2.8: Favourites.
    case starFill = "star.fill"
    /// 2.8: Room anyone can join.
    case number = "number"
    /// 2.8: Room people must be invited to or ask to join.
    case lock = "lock"
    /// 2.8: A dialog title's room glyph for a room people must be invited to.
    case lockFill = "lock.fill"
    /// 2.8: Degraded federation.
    case exclamationmarkTriangle = "exclamationmark.triangle"
    /// 2.8: Not delivered.
    case exclamationmarkCircleFill = "exclamationmark.circle.fill"
    /// 2.8: Draft.
    case pencil = "pencil"
    /// 2.8: Alerts hidden.
    case bellSlash = "bell.slash"
    /// 2.8: Notification level.
    case bell = "bell"
    /// 2.8: Every message notifies.
    case bellAndWavesLeftAndRight = "bell.and.waves.left.and.right"
    /// 2.8: Swipe actions.
    case messageBadgeFilledFill = "message.badge.filled.fill"
    /// 2.8: Swipe actions.
    case messageFill = "message.fill"
    /// 2.8: Swipe actions.
    case bellSlashFill = "bell.slash.fill"
    /// 2.8: Swipe actions.
    case bellFill = "bell.fill"
    /// 2.8: Unread mentions, jump pills.
    case arrowDown = "arrow.down"
    /// 2.8: Unread mentions, jump pills.
    case arrowUp = "arrow.up"
    /// 2.8: More.
    case ellipsis = "ellipsis"
    /// 2.8: More conditions.
    case ellipsisCircle = "ellipsis.circle"
    /// 2.8: Close.
    case xmark = "xmark"
    /// 2.8: Header tabs.
    case textBubble = "text.bubble"
    /// 2.8: Header tabs.
    case bubbleLeftAndTextBubbleRight = "bubble.left.and.text.bubble.right"
    /// 2.8: Header tabs.
    case pin = "pin"
    /// 2.8: Header tabs.
    case photoOnRectangle = "photo.on.rectangle"
    /// 2.8: Header tabs.
    case bubbleLeftAndTextBubbleRightFill = "bubble.left.and.text.bubble.right.fill"
    /// 2.8: Header tabs.
    case pinFill = "pin.fill"
    /// 2.8: Call.
    case video = "video"
    /// 2.8: Header tabs.
    case square3Layers3d = "square.3.layers.3d"
    /// 2.8: Reply context.
    case arrowshapeTurnUpLeft = "arrowshape.turn.up.left"
    /// 2.8: Hover bar and message actions.
    case arrowshapeTurnUpRight = "arrowshape.turn.up.right"
    /// 2.8: Add Reaction.
    case fabricFaceSmilingBadgePlus = "fabric.face.smiling.badge.plus"
    /// 2.8: Emoji, the custom outline face. The system's `face.smiling` and `face.smiling.inverse` swap their outline and
    /// solid forms between light and dark on macOS 27, so neither draws one shape in every appearance (CR-W14-55).
    case fabricFaceSmiling = "fabric.face.smiling"
    /// 2.8: Formatting toggle.
    case textformat = "textformat"
    /// 2.8: Slash commands.
    case fabricSlashSquare = "fabric.slash.square"
    /// 2.8: Send.
    case paperplaneFill = "paperplane.fill"
    /// 2.8: Formatting row.
    case bold = "bold"
    /// 2.8: Formatting row.
    case italic = "italic"
    /// 2.8: Formatting row.
    case underline = "underline"
    /// 2.8: Formatting row.
    case strikethrough = "strikethrough"
    /// 2.8: Formatting row.
    case link = "link"
    /// 2.8: Formatting row.
    case listNumber = "list.number"
    /// 2.8: Formatting row.
    case listBullet = "list.bullet"
    /// 2.8: Formatting row.
    case textQuote = "text.quote"
    /// 2.8: Formatting row.
    case chevronLeftForwardslashChevronRight = "chevron.left.forwardslash.chevron.right"
    /// 2.8: Formatting row.
    case curlybracesSquare = "curlybraces.square"
    /// 2.8: Add menu.
    case heartSquare = "heart.square"
    /// 2.8: Add menu.
    case doc = "doc"
    /// 2.8: Add menu.
    case location = "location"
    /// 2.8: Add menu.
    case chartBarXaxis = "chart.bar.xaxis"
    /// 2.8: Create menu.
    case person2 = "person.2"
    /// 2.8: Create menu.
    case squareGrid2x2 = "square.grid.2x2"
    /// A keyboard.
    case keyboard = "keyboard"
    /// 2.8: Create menu.
    case globe = "globe"
    /// 2.8: Group mention.
    case megaphone = "megaphone"
    /// 2.8: Copy.
    case docOnDoc = "doc.on.doc"
    /// 2.8: Message menu.
    case squareAndArrowUp = "square.and.arrow.up"
    /// 2.8: Message menu.
    case pinSlash = "pin.slash"
    /// 2.8: Message menu.
    case exclamationmarkBubble = "exclamationmark.bubble"
    /// 2.8: Message menu.
    case trash = "trash"
    /// 2.8: Header ⋯ menu.
    case infoCircle = "info.circle"
    /// 2.8: Header ⋯ menu.
    case starSlash = "star.slash"
    /// 2.8: Header ⋯ menu.
    case messageBadge = "message.badge"
    /// 2.8: Header ⋯ menu.
    case message = "message"
    /// 2.8: Header ⋯ menu.
    case arrowDownToLine = "arrow.down.to.line"
    /// 2.8: Header ⋯ menu.
    case tag = "tag"
    /// 2.8: Header ⋯ menu.
    case calendar = "calendar"
    /// 2.8: Header ⋯ menu.
    case rectanglePortraitAndArrowRight = "rectangle.portrait.and.arrow.right"
    /// 2.8: Media.
    case playFill = "play.fill"
    /// Stops a manually playing inline animation.
    case stopFill = "stop.fill"
    /// 2.8: Media.
    case squareAndArrowDown = "square.and.arrow.down"
    /// 2.8: File types.
    case docFill = "doc.fill"
    /// 2.8: File types.
    case docTextFill = "doc.text.fill"
    /// 2.8: File types.
    case photoFill = "photo.fill"
    /// 2.8: File types.
    case filmFill = "film.fill"
    /// 2.8: File types.
    case musicNote = "music.note"
    /// 2.8: File types.
    case docZipper = "doc.zipper"
    /// 2.8: Location.
    case locationFill = "location.fill"
    /// 2.8: Poll.
    case circle = "circle"
    /// 2.8: Poll.
    case checkmarkCircleFill = "checkmark.circle.fill"
    /// 2.8: Poll.
    case checkmark = "checkmark"
    /// 2.8: Local notice.
    case eye = "eye"
    /// 2.8: System rows.
    case personBadgePlus = "person.badge.plus"
    /// 2.8: System rows.
    case personBadgeMinus = "person.badge.minus"
    /// 2.8: System rows.
    case nosign = "nosign"
    /// 2.8: System rows.
    case phone = "phone"
    /// 2.8: System rows.
    case phoneArrowDownLeft = "phone.arrow.down.left"
    /// 2.8: System rows.
    case archivebox = "archivebox"
    /// 2.8: System rows.
    case arrowUturnBackward = "arrow.uturn.backward"
    /// 2.8: System rows.
    case serverRack = "server.rack"
    /// 2.8: System rows.
    case handRaised = "hand.raised"
    /// 2.8: System rows.
    case envelope = "envelope"
    /// 2.8: System rows.
    case clockArrowCirclepath = "clock.arrow.circlepath"
    /// 3.24: Settings › Sync in the pane list.
    case arrowTriangle2Circlepath = "arrow.triangle.2.circlepath"
    /// 2.8: Room settings rows.
    case arrowUpCircle = "arrow.up.circle"
    /// 2.8: Room settings rows.
    case exclamationmarkCircle = "exclamationmark.circle"
    /// 2.8: Room settings rows.
    case personCropCircleBadgePlus = "person.crop.circle.badge.plus"
    /// 2.8: Encrypted.
    case checkmarkShield = "checkmark.shield"
    /// 2.8: Not encrypted.
    case shieldSlash = "shield.slash"
    /// 2.8: Waiting for keys.
    case fabricShieldDotted = "fabric.shield.dotted"
    /// 2.8: Undecryptable.
    case xmarkShield = "xmark.shield"
    /// 2.8: Authenticity, unverified device, identity changed.
    case exclamationmarkShield = "exclamationmark.shield"
    /// 2.8: Verification request.
    case personBadgeShieldCheckmark = "person.badge.shield.checkmark"
    /// 2.8: Verified.
    case checkmarkSealFill = "checkmark.seal.fill"
    /// 2.8: Devices.
    case laptopcomputer = "laptopcomputer"
    /// 2.8: Devices.
    case desktopcomputer = "desktopcomputer"
    /// 2.8: Devices.
    case iphone = "iphone"
    /// 2.8: Devices.
    case laptopcomputerAndIphone = "laptopcomputer.and.iphone"
    /// 2.8: Recovery key, QR.
    case keyFill = "key.fill"
    /// 2.8: Recovery key, QR.
    case qrcode = "qrcode"
    /// 2.8: Recovery key, QR.
    case qrcodeViewfinder = "qrcode.viewfinder"
    /// 2.8: Retry.
    case arrowClockwise = "arrow.clockwise"
    /// 2.8: Offline.
    case wifiSlash = "wifi.slash"
    /// 2.8: Banners.
    case exclamationmarkTriangleFill = "exclamationmark.triangle.fill"
    /// 2.8: Banners.
    case infoCircleFill = "info.circle.fill"
    /// 2.8: Locked or suspended account.
    case personCropCircleBadgeExclamationmark = "person.crop.circle.badge.exclamationmark"
    /// 2.8: Store unavailable.
    case externaldriveBadgeExclamationmark = "externaldrive.badge.exclamationmark"
    /// 2.8: Search contexts.
    case bubbleLeft = "bubble.left"
    /// 2.8: Picker categories.
    case clock = "clock"
    /// 2.8: Picker categories.
    case leaf = "leaf"
    /// 2.8: Picker categories.
    case forkKnife = "fork.knife"
    /// 2.8: Picker categories.
    case sportscourt = "sportscourt"
    /// 2.8: Picker categories.
    case car = "car"
    /// 2.8: Picker categories.
    case lightbulb = "lightbulb"
    /// 2.8: Picker categories.
    case heart = "heart"
    /// 2.8: Picker categories.
    case flag = "flag"
    /// 2.8: Opens the server's website.
    case arrowUpForwardApp = "arrow.up.forward.app"
    /// 2.8: Settings panes.
    case gearshape = "gearshape"
    /// 2.8: Settings panes.
    case bellBadge = "bell.badge"
    /// 2.8: Settings panes.
    case internaldrive = "internaldrive"
    /// 2.8: Settings panes.
    case point3ConnectedTrianglepathDotted = "point.3.connected.trianglepath.dotted"
    /// 2.8: Settings panes.
    case paintbrush = "paintbrush"
    /// The Accessibility Settings pane.
    case accessibility = "accessibility"
    /// 2.8: Settings panes.
    case plusCircle = "plus.circle"
    /// 2.8: Call controls.
    case micFill = "mic.fill"
    /// 2.8: Call controls.
    case micSlashFill = "mic.slash.fill"
    /// 2.8: Call controls.
    case videoFill = "video.fill"
    /// 2.8: Call controls.
    case videoSlashFill = "video.slash.fill"
    /// 2.8: Call controls.
    case rectangleOnRectangle = "rectangle.on.rectangle"
    /// 2.8: Call controls.
    case phoneDownFill = "phone.down.fill"
    /// 2.8: Call controls.
    case display = "display"
    /// 2.8: Call controls.
    case chevronUp = "chevron.up"
    /// 2.8: Call window and docked call bar.
    case headphones = "headphones"
    /// 2.8: Call window and docked call bar.
    case paperplane = "paperplane"
    /// 2.8: Call window and docked call bar.
    case arrowDownRightAndArrowUpLeftRectangle = "arrow.down.right.and.arrow.up.left.rectangle"
    /// 2.8: Call window and docked call bar.
    case arrowUpLeftAndArrowDownRightRectangle = "arrow.up.left.and.arrow.down.right.rectangle"
    /// 2.8: Call window and docked call bar.
    case arrowUpForwardSquare = "arrow.up.forward.square"
    /// 2.8: Call window and docked call bar.
    case square = "square"
    /// 2.8: Monogram fallback, a person whose name yields no character (C28).
    case personFill = "person.fill"
    /// 3.11.12: the formatting row's Divider, behind Slack's own glyph.
    case minus = "minus"
    /// 2.8: Media viewer (C71): Zoom Out.
    case minusMagnifyingglass = "minus.magnifyingglass"
    /// 2.8: Media viewer (C71): Zoom In.
    case plusMagnifyingglass = "plus.magnifyingglass"
    /// 2.8: Media viewer (C71): Actual Size.
    case arrowUpLeftAndArrowDownRight = "arrow.up.left.and.arrow.down.right"
    /// 2.8: Media viewer (C71): Zoom to Fit.
    case arrowDownRightAndArrowUpLeft = "arrow.down.right.and.arrow.up.left"

    /// Whether the symbol is one of the four custom symbols, loaded from Fabric's asset catalogue.
    package var isCustom: Bool {
        switch self {
        case .fabricFaceSmiling, .fabricFaceSmilingBadgePlus, .fabricSlashSquare, .fabricShieldDotted: true
        default: false
        }
    }
}
