internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Room Settings' Permissions, Roles and Addresses cards (the spec's `m.room.power_levels` and `m.room.canonical_alias`),
/// drawn as the tab's other cards are, under them. Matrix's numeric power levels read as Slack-style roles: a level at the
/// room's default is Everyone or Member, 50 is Moderator, 100 is Admin, anything else Custom with its number. Permissions
/// says who may do each action; Roles lists the people with a role; Addresses shows the published address and the
/// alternatives. Every Edit, Change, Remove and Add is offered only where the room's rules let the account make that
/// change (`RoomPermissions.setting(_:to:)`, the `m.room.canonical_alias` level), and the values stay readable to anyone.
/// Each change is queued through `RoomSettingsAdmin`, and the cards are read again once the server took it. The tab keeps
/// the cards' handlers (`RoomAdminActions`), so a handler holds the tab and the session weakly: a strong one would keep
/// both, and the session's model tasks, alive after the window closed.
extension MainWindowController {
    /// The window a Room Settings question or message opens on: the details sheet, or the sheet on top of it (Server
    /// Administration's), where the person is. A sheet begun on the main window while the details are attached to it is
    /// queued behind them by AppKit and comes up only once they close (row B11, 2026-11-17); with no details open, the
    /// main window.
    var detailsQuestionWindow: NSWindow? {
        Self.topmostSheet(of: details.sheetWindow ?? window)
    }

    /// Loads each administration section independently. A later load owns the results as soon as it starts.
    func loadRoomAdmin(into tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        details.adminLoads &+= 1
        let load = details.adminLoads
        readDirectoryListing(of: room, into: tab, session: session)
        let presentation = applyDirectoryCard(in: tab, room: room, session: session)
        let admin = session.surface.admin.roomSettings
        let upgrader = session.surface.admin.upgrader
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let capabilities = session.capabilities.current
        let bannedLimit = presentation.bannedLimit
        let bansRevision = presentation.bansRevision
        let clock = OpenedClock.continuous(of: parts.time)
        let grace = AppKitSettingsCardSection.loadingGrace
        let reads: [(label: String, read: @Sendable () async -> RoomAdminSectionResult)] = [
            ("roomAdmin.addresses", { .addresses(await admin.addresses(of: room)) }),
            ("roomAdmin.permissions", { .permissions(await admin.permissions(of: room)) }),
            ("roomAdmin.bans", { .bans(await MainWindowController.bannedPeople(of: room, for: user, limit: bannedLimit, readers: readers)) }),
            ("roomAdmin.acl", { .acl(await admin.serverACL(of: room)) }),
            ("roomAdmin.policy", { .policy(await admin.policyServer(of: room, capabilities: capabilities)) }),
            ("roomAdmin.upgrade", { .upgrade(await upgrader.plan(of: room)) }),
            ("roomAdmin.loading", {
                try? await clock.sleep(for: grace)
                return .loading
            }),
        ]
        let progress = RoomAdminLoadProgress(owner: self, tab: tab, session: session)
        session.ui.spawn { _ in
            await MainWindowController.readAdminSections(reads) { result in
                if !progress.presented {
                    await progress.owner?.details.adminCardsRead?(load)
                    progress.presented = true
                }
                guard let owner = progress.owner, let tab = progress.tab, let session = progress.session, !Task.isCancelled,
                    owner.session === session, owner.details.room == room, owner.details.adminLoads == load
                else {
                    return false
                }
                if let section = result.section {
                    progress.waiting.remove(section)
                    if case .bans(let banned) = result {
                        guard presentation.bannedLimit == bannedLimit, presentation.bansRevision == bansRevision else {
                            return !progress.waiting.isEmpty
                        }
                        if let banned {
                            presentation.bans = banned
                            owner.showBannedPeople(presentation, in: tab, room: room, session: session)
                            return !progress.waiting.isEmpty
                        }
                        if presentation.bans != nil { return !progress.waiting.isEmpty }
                    }
                    let actions = RoomAdminActions()
                    let cards = owner.adminSectionCards(result, section: section, actions: actions, tab: tab, room: room, session: session)
                    presentation.show(section, cards: cards, actions: actions)
                } else {
                    var showPolicy = false
                    if case .known(let versions) = capabilities.versions {
                        showPolicy = versions.advertises(atLeast: MatrixVersion(major: 1, minor: 18))
                    }
                    for section in RoomAdminSection.allCases
                    where progress.waiting.contains(section) && (section != .policy || showPolicy) && !presentation.hasCards(section) {
                        let actions = RoomAdminActions()
                        let cards = owner.adminSectionStatus(section, status: .loading, actions: actions) {}
                        presentation.show(section, cards: cards, actions: actions)
                    }
                }
                tab.appendix = presentation.cards
                return !progress.waiting.isEmpty
            }
        }
    }

    /// Runs the administration `reads` together under the current activity and hands each answer to `deliver` on the
    /// main actor as it arrives, until `deliver` wants no more. The group's body runs off the main actor, so everything
    /// that touches the window stays in `deliver`.
    nonisolated private static func readAdminSections(
        _ reads: [(label: String, read: @Sendable () async -> RoomAdminSectionResult)],
        deliver: @escaping @MainActor (RoomAdminSectionResult) async -> Bool
    ) async {
        await withTrackedTaskGroup(in: Activity.current, of: RoomAdminSectionResult.self) { group in
            for (label, read) in reads {
                group.addTask(label) { await read() }
            }
            defer { group.cancelAll() }
            while let result = await group.next(), await deliver(result) {}
        }
    }

    /// Updates only the directory card, retaining the other cards and their live action targets.
    func refreshDirectoryCard(in tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        _ = applyDirectoryCard(in: tab, room: room, session: session)
    }

    /// Redraws the server ACL cards at once from the ACL last shown, retaining the other cards, so a change that has just
    /// started shows before the reads come back.
    func refreshACLCard(in tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard let presentation = tab.adminActions as? RoomAdminCardsPresentation, let acl = details.shownACL else {
            return
        }
        let actions = RoomAdminActions()
        let cards = adminSectionCards(.acl(.read(.known(acl))), section: .acl, actions: actions, tab: tab, room: room, session: session)
        presentation.show(.acl, cards: cards, actions: actions)
        tab.appendix = presentation.cards
    }

    /// Installs the current directory card in the shared appendix.
    private func applyDirectoryCard(in tab: RoomSettingsTabController, room: RoomId, session: AccountSession) -> RoomAdminCardsPresentation {
        let presentation = (tab.adminActions as? RoomAdminCardsPresentation) ?? RoomAdminCardsPresentation()
        tab.adminActions = presentation
        let directoryActions = RoomAdminActions()
        let directory = directoryCard(actions: directoryActions, tab: tab, room: room, session: session)
        presentation.show(.directory, cards: [directory].compactMap(\.self), actions: directoryActions)
        tab.appendix = presentation.cards
        return presentation
    }

    /// Renders the answer through the existing card builders. A supported card with an unreadable answer has its own retry.
    private func adminSectionCards(
        _ reading: RoomAdminSectionResult, section: RoomAdminSection, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> [NSView] {
        switch reading {
        case .addresses(.read(.known(let addresses))):
            return [addressCard(addresses, actions: actions, tab: tab, room: room, session: session)]
        case .permissions(.read(.known(let permissions))):
            return permissionCards(permissions, actions: actions, tab: tab, room: room, session: session)
        case .acl(let acl):
            if let card = aclCard(acl, actions: actions, tab: tab, room: room, session: session) {
                return [card]
            }
        case .policy(.notSupported):
            return []
        case .policy(let policy):
            if let card = policyCard(policy, actions: actions, tab: tab, room: room, session: session) {
                return [card]
            }
        case .upgrade(let plan):
            if let card = upgradeCard(of: room, plan: plan, actions: actions, session: session) {
                return [card]
            }
        case .addresses(.read(.confirmedAbsent)), .permissions(.read(.confirmedAbsent)):
            return adminSectionStatus(section, status: .empty, actions: actions) {}
        case .addresses, .permissions, .bans, .loading:
            break
        }
        return adminSectionStatus(section, status: .unavailable, actions: actions) { [weak self, weak session, weak tab] in
            guard let self, let session, let tab, self.session === session, self.details.room == room else { return }
            self.loadRoomAdmin(into: tab, room: room, session: session)
        }
    }

    /// Makes a placeholder in the same measured slot as the relevant Settings card.
    private func adminSectionStatus(
        _ section: RoomAdminSection, status: RoomAdminSectionStatus, actions: RoomAdminActions, retry: @escaping @MainActor () -> Void
    ) -> [NSView] {
        section.titles.map { title in
            let row: SettingsRow
            switch status {
            case .loading:
                let words = FormKit.label(FormsCopy.adminReading(title), font: FormKit.metaFont, ink: .metaText)
                row = .status(AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: words))
            case .empty:
                row = .note(FormsCopy.adminSectionEmpty)
            case .unavailable:
                let line = FormWeatherLine(
                    FormsCopy.adminSectionUnavailable, buttonTitle: FormsCopy.tryAgain, target: actions,
                    action: #selector(RoomAdminActions.fire(_:)))
                line.button?.tag = actions.add(retry)
                row = .status(line)
            }
            return adminCard(title, rows: [row], handlers: [], actions: actions)
        }
    }

    // MARK: Permissions and roles

    /// The Permissions card and the Roles card of `permissions`.
    private func permissionCards(
        _ permissions: RoomPermissions, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> [NSView] {
        let levels = permissions.facts.levels
        let policies = RoomAdminWords.permissionLines(of: levels)
        let changeable = policies.compactMap { line -> RoomAdminPermissionEdit? in
            guard let target = line.target, Self.allows(permissions, target, line.level) else { return nil }
            let choices = target == .action(.scalar(.usersDefault))
                ? RoomAdminWords.defaultRoleChoices : RoomAdminWords.permissionChoices(levels: levels)
            let allowed = choices.filter { Self.allows(permissions, target, $0.level) }
            guard !allowed.isEmpty else { return nil }
            return RoomAdminPermissionEdit(title: line.title, target: target, current: line.level, choices: allowed)
        }
        let edit = #selector(RoomAdminActions.fire(_:))
        // The heading stands above the card as every administration section's does, and the card's action is its last
        // row, as the others put theirs (N28L-28: Permissions alone drew its heading inside its card).
        var rows: [SettingsRow] = policies.map { line -> SettingsRow in
            let value: String
            if line.explanation != nil {
                value = FormsCopy.mixedPermission
            } else if line.target == .action(.scalar(.usersDefault)) {
                value = RoomAdminWords.defaultRole(line.level)
            } else {
                value = RoomAdminWords.permission(line.level, levels: levels)
            }
            return .pair(label: line.title, value: value, explanation: line.explanation)
        }
        if !changeable.isEmpty {
            rows.append(.action(symbol: nil, title: FormsCopy.editPermissions, action: edit))
        }
        let handlers: [@MainActor () -> Void] = changeable.isEmpty ? [] : [
            { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else { return }
                self.askWhichPermission(changeable, permissions: permissions, tab: tab, room: room, session: session)
            }
        ]
        let permissionsCard = adminCard(L10n.roomAdminPermissionsTitle(), rows: rows, handlers: handlers, actions: actions)
        var roleRows: [SettingsRow] = []
        var roleHandlers: [@MainActor () -> Void] = []
        // A version 12 room's creators stand above every level and are never in the list: they show first, as admins no
        // one can change.
        for user in permissions.elevatedCreators.users {
            roleRows.append(settingsRole(user, role: L10n.detailsRoleCreator(), editable: false, room: room, session: session))
        }
        let people = permissions.explicitUsers.filter { $0.value > levels.usersDefault }.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }
        for (user, level) in people {
            let name = memberName(of: user)
            let choices = RoomAdminWords.roleChoices(levels: levels).filter { Self.allows(permissions, .user(user), $0.level) }
            let editable = choices.contains { $0.level != level } && Self.allows(permissions, .user(user), level)
            roleRows.append(settingsRole(user, role: RoomAdminWords.role(level, levels: levels), editable: editable, room: room, session: session))
            if editable {
                roleHandlers.append { [weak self, weak tab, weak session] in
                    guard let self, let tab, let session else {
                        return
                    }
                    self.askLevel(
                        of: .user(user), title: L10n.roomAdminChangeRoleQuestion(name: UserText(name)), detail: L10n.roomAdminRoleDetail(), choices: choices,
                        current: level, permissions: permissions, tab: tab, room: room, session: session)
                }
            }
        }
        // Whether the account may give a role to someone without one: judged on a person the levels do not name.
        let newcomer = try? UserId("@someone:example.org")
        let grantable = newcomer.map { person in
            RoomAdminWords.roleChoices(levels: levels).contains { $0.level > levels.usersDefault && Self.allows(permissions, .user(person), $0.level) }
        } ?? false
        if grantable {
            roleRows.append(.action(symbol: .personBadgePlus, title: L10n.roomAdminAddRole(), action: #selector(RoomAdminActions.fire(_:))))
            roleHandlers.append { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else {
                    return
                }
                self.askNewRole(levels: levels, permissions: permissions, tab: tab, room: room, session: session)
            }
        }
        guard !roleRows.isEmpty else {
            return [permissionsCard]
        }
        return [permissionsCard, adminCard(L10n.roomAdminRolesTitle(), rows: roleRows, handlers: roleHandlers, actions: actions)]
    }

    /// The overview offers one Edit action. The first choice names which policy to edit, and the next shows its value.
    private func askWhichPermission(
        _ policies: [RoomAdminPermissionEdit], permissions: RoomPermissions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) {
        let question = Confirmation(
            message: L10n.roomAdminPermissionsTitle(), detail: FormsCopy.permissionPickerHelp,
            confirmTitle: L10n.roomAdminNext(), chooserWidth: AppKitSettingsValueLayout.permissionSheetWidth)
        ask(about: room, of: session.surface.key, details: true) {
            session.ui.chooseOption(question, options: policies.map(\.title), selected: nil, on: detailsQuestionWindow, answer: $0)
        } answer: { [weak self, weak tab, weak session] answer in
            guard case .chosen(let index) = answer, policies.indices.contains(index), let self, let tab, let session else { return }
            let policy = policies[index]
            self.askLevel(
                of: policy.target, title: policy.title, detail: L10n.roomAdminPermissionDetail(), choices: policy.choices,
                current: policy.current, permissions: permissions, tab: tab, room: room, session: session)
        }
    }

    /// A compact role row with the room portrait and the same Creator vocabulary as Members.
    private func settingsRole(_ user: UserId, role: String, editable: Bool, room: RoomId, session: AccountSession) -> SettingsRow {
        let name = memberName(of: user)
        let spoken = (name == user.rawValue ? [name, role] : [name, user.rawValue, role]).joined(separator: ", ")
        let button: (String, Selector)? = editable ? (L10n.roomAdminChangeRole(), #selector(RoomAdminActions.fire(_:))) : nil
        return .person(SettingsPersonRow(
            user: user.rawValue, name: UserText(name), lines: [], spoken: spoken, button: button, avatars: session.avatars, room: room, role: role))
    }

    /// Whether `permissions` let the account set `target` to `level`.
    private static func allows(_ permissions: RoomPermissions, _ target: PermissionTarget, _ level: Int64) -> Bool {
        guard let level = try? PowerLevel(level), case .edit = permissions.setting(target, to: level) else {
            return false
        }
        return true
    }

    /// Starts at the saved level and accepts only a changed preset or an authorized custom value.
    private func askLevel(
        of target: PermissionTarget, title: String, detail: String, choices: [RoomAdminChoice], current: Int64,
        permissions: RoomPermissions, minimum: Int64 = -RoomPermissions.roomMaximum,
        tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) {
        var levels: Set<Int64> = []
        var shown = choices.filter { levels.insert($0.level).inserted }
        if !shown.contains(where: { $0.level == current }) {
            shown.insert(RoomAdminChoice(title: L10n.roomAdminCustomLevel(level: Int(clamping: current)), level: current), at: 0)
        }
        let options = shown
        let selected = options.firstIndex { $0.level == current }
        let question = Confirmation(
            message: title, detail: detail, confirmTitle: FormsCopy.saveChanges, optionBehavior: .edit(alternate: options.count))
        ask(about: room, of: session.surface.key, details: true) {
            session.ui.chooseOption(
                question, options: options.map(\.title) + [FormsCopy.customLevelOption], selected: selected, on: detailsQuestionWindow, answer: $0)
        } answer: { [weak self, weak tab, weak session] answer in
            guard case .chosen(let index) = answer, index != selected, let self, let tab, let session else {
                return
            }
            if index == options.count {
                self.askCustomLevel(
                    of: target, current: current, permissions: permissions, minimum: minimum, tab: tab, room: room, session: session)
            } else if options.indices.contains(index) {
                self.finishLevelChange(of: target, to: options[index], permissions: permissions, tab: tab, room: room, session: session)
            }
        }
    }

    /// Custom… opens a bounded integer field with inline validation. Nothing is written until Save Changes.
    private func askCustomLevel(
        of target: PermissionTarget, current: Int64, permissions: RoomPermissions, minimum: Int64,
        tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) {
        let lower = max(-RoomPermissions.roomMaximum, minimum)
        let upper = min(RoomPermissions.roomMaximum, permissions.grantCeiling)
        guard lower <= upper else {
            return
        }
        let range = lower...upper
        let question = Confirmation(
            message: FormsCopy.customLevelTitle, detail: FormsCopy.customLevelBounds(range), confirmTitle: FormsCopy.saveChanges, stepperRange: range)
        ask(about: room, of: session.surface.key, details: true) {
            session.ui.askForText(
                question, placeholder: FormsCopy.customLevelTitle, initial: String(current), on: detailsQuestionWindow,
                validating: { text in
                    guard let value = Int64(text), range.contains(value) else { return FormsCopy.customLevelBounds(range) }
                    guard value != current else { return FormsCopy.customLevelUnchanged }
                    return Self.allows(permissions, target, value) ? nil : FormsCopy.customLevelNotAllowed
                }, answer: $0)
        } answer: { [weak self, weak tab, weak session] answer in
            guard case .confirmed(let value) = answer, let level = Int64(value), level != current, range.contains(level),
                let self, let tab, let session else {
                return
            }
            let choice = RoomAdminChoice(title: L10n.roomAdminCustomLevel(level: Int(clamping: level)), level: level)
            self.finishLevelChange(of: target, to: choice, permissions: permissions, tab: tab, room: room, session: session)
        }
    }

    /// Commits a level the room allows. A change that cannot be undone by this account keeps its confirmation.
    private func finishLevelChange(
        of target: PermissionTarget, to choice: RoomAdminChoice, permissions: RoomPermissions,
        tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) {
        guard Self.allows(permissions, target, choice.level) else {
            return
        }
        guard case .user(let user) = target else {
            setLevel(of: target, to: choice.level, tab: tab, room: room, session: session)
            return
        }
        confirmLevelChange(of: user, to: choice, own: permissions.ownPower, in: session, on: detailsQuestionWindow) { [weak self, weak tab, weak session] in
            guard let self, let tab, let session else {
                return
            }
            self.setLevel(of: target, to: choice.level, tab: tab, room: room, session: session)
        }
    }

    /// Chooses one joined person without an elevated role, then asks which level they should receive.
    private func askNewRole(levels: RoomPowerLevels, permissions: RoomPermissions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let question = Confirmation(message: L10n.roomAdminAddRoleQuestion(), detail: L10n.roomAdminAddRoleDetail(), confirmTitle: L10n.roomAdminNext())
        let picker = RoomRoleMemberPicker(photos: SuggestionPhotoSource(images: session.avatars))
        let account = session.surface.account.userId
        let readers = session.surface.readers
        picker.search = { [weak self, weak session, weak picker] text, revision in
            guard let session else { return }
            session.ui.spawn { [weak self, weak session, weak picker] _ in
                let people = await Self.roleMemberMatches(text, room: room, account: account, readers: readers)
                guard let self, let session, self.session === session, self.details.room == room else { return }
                picker?.show(people, revision: revision)
            }
        }
        ask(about: room, of: session.surface.key, details: true) {
            session.ui.chooseRoleMember(question, picker: picker, on: detailsQuestionWindow, answer: $0)
        } answer: { [weak self, weak tab, weak session] member in
            guard let member, let self, let tab, let session, levels.usersDefault < RoomPermissions.roomMaximum else { return }
            let user = member.user
            let choices = RoomAdminWords.roleChoices(levels: levels).filter { $0.level > levels.usersDefault && Self.allows(permissions, .user(user), $0.level) }
            let name = UserText(member.name ?? user.rawValue)
            self.askLevel(
                of: .user(user), title: L10n.roomAdminChangeRoleQuestion(name: name), detail: L10n.roomAdminRoleDetail(),
                choices: choices, current: permissions.explicitUsers[user] ?? levels.usersDefault, permissions: permissions,
                minimum: levels.usersDefault + 1, tab: tab, room: room, session: session)
        }
    }

    /// Searches the same local member index as the Members tab and gates each result with the room's current powers.
    nonisolated static func roleMemberMatches(
        _ text: String, room: RoomId, account: UserId, readers: ReaderPool
    ) async -> [PersonSuggestion]? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [PersonSuggestion]? in
                guard case .known(let permissions) = try RoomPermissions.read(of: room, for: account, in: snapshot) else { return nil }
                let baseline = permissions.facts.levels.usersDefault
                guard baseline < RoomPermissions.roomMaximum, let grant = try? PowerLevel(baseline + 1), grant.value <= permissions.grantCeiling else {
                    return []
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let typed = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
                let parameters = MemberListParameters(room: room, rows: PageRows(clamping: Int.max), filter: MemberFilter(typed))
                let people = try MemberListDefinition(own: account).read(parameters, in: snapshot).members
                let eligible = people.lazy.filter { person in
                    guard person.membership == .join, person.id != account, (permissions.explicitUsers[person.id] ?? baseline) <= baseline,
                        case .edit = permissions.setting(.user(person.id), to: grant)
                    else { return false }
                    return true
                }
                return Array(eligible.prefix(RoomRoleMemberPicker.resultLimit).map { person in
                    // The picker shows each person's user ID under their name, so a name the room disambiguates with
                    // that ID ("Sam (@sam:example.org)") is shown without it.
                    let name: UserText? = if case .named(let name) = person.label { RoomRoleMemberPicker.nameWithoutOwnID(name, of: person.id) } else { nil }
                    let photo: MxcUri? = if case .media(let photo) = person.avatar { photo } else { nil }
                    return PersonSuggestion(user: person.id, displayName: name, showsUserID: true, photo: photo)
                })
            }.value
        } catch {
            Log.ui.error("room members for a role could not be read: \(cases: error)")
            return nil
        }
    }

    /// Queues the level change and reads the cards again once the server took it.
    private func setLevel(of target: PermissionTarget, to level: Int64, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard let level = try? PowerLevel(level) else {
            return
        }
        let admin = session.surface.admin.roomSettings
        settle(tab: tab, room: room, session: session) {
            await admin.setLevel(target, to: level, in: room)
        }
    }

    // MARK: Addresses

    /// The Addresses card: the published address, then each alternative, then Add.
    private func addressCard(
        _ addresses: RoomAddresses, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> NSView {
        let editable = (try? EventType("m.room.canonical_alias")).map { details.facts?.capabilities.sendState($0, stateKey: "") == .allowed } ?? false
        var rows: [SettingsRow] = [
            .label(
                label: L10n.roomAdminPublishedAddress(), value: addresses.main?.rawValue ?? L10n.roomAdminNoAddress(), placeholder: addresses.main == nil,
                line: L10n.roomAdminPublishedAddressLine(), glyph: nil, link: editable ? (FormsCopy.edit, #selector(RoomAdminActions.fire(_:))) : nil,
                monospaced: false)
        ]
        var handlers: [@MainActor () -> Void] = []
        if editable {
            handlers.append { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else {
                    return
                }
                self.askAddress(main: true, current: addresses.main?.rawValue ?? "", addresses: addresses, tab: tab, room: room, session: session)
            }
        }
        for alias in addresses.alternatives {
            rows.append(
                .label(
                    label: L10n.roomAdminAlternativeAddress(), value: alias.rawValue, placeholder: false, line: nil, glyph: nil,
                    link: editable ? (L10n.roomAdminRemove(), #selector(RoomAdminActions.fire(_:))) : nil, monospaced: false))
            if editable {
                handlers.append { [weak self, weak tab, weak session] in
                    guard let self, let tab, let session else {
                        return
                    }
                    self.confirmRemoval(of: alias, tab: tab, room: room, session: session)
                }
            }
        }
        if editable {
            rows.append(.action(symbol: .plus, title: L10n.roomAdminAddAlternative(), action: #selector(RoomAdminActions.fire(_:))))
            handlers.append { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else {
                    return
                }
                self.askAddress(main: false, current: "", addresses: addresses, tab: tab, room: room, session: session)
            }
        }
        return adminCard(L10n.roomAdminAddressesTitle(), rows: rows, handlers: handlers, actions: actions)
    }

    /// Asks for an address, then publishes it in the directory when the room does not have it yet and makes it the main
    /// address (`main`) or an alternative.
    private func askAddress(main: Bool, current: String, addresses: RoomAddresses, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let question = Confirmation(
            message: main ? L10n.roomAdminPublishedAddress() : L10n.roomAdminAddAlternativeQuestion(), detail: L10n.roomAdminAddressDetail(),
            confirmTitle: FormsCopy.saveChanges)
        ask(about: room, of: session.surface.key, details: true) {
            session.ui.askForText(
                question, placeholder: L10n.roomAdminAddressPlaceholder(), initial: current, on: detailsQuestionWindow,
                validating: { (try? RoomAlias($0)) == nil ? L10n.roomAdminNotAnAddress() : nil }, answer: $0)
        } answer: { [weak self] answer in
            guard case .confirmed(let text) = answer, let self, text != current else {
                return
            }
            guard let alias = try? RoomAlias(text) else {
                return
            }
            let admin = session.surface.admin.roomSettings
            let known = addresses.main == alias || addresses.alternatives.contains(alias)
            // A new address is published and the room can name it only once the server took it (the naming is checked
            // against the server's directory), so the record waits for the server here: it is a confirmed act the quit
            // waits for and asks about (Quit Fabric?, "still being saved"), never ordinary work the quit cancels and
            // loses without a word. A publish the server refused says its own reason (`publishThenSet`).
            self.settle(tab: tab, room: room, session: session) {
                await Self.publishThenSet(alias, main: main, known: known, in: room, admin: admin)
            }
        }
    }

    /// Publishes `alias` in the directory when the room does not have it yet (`known` false), then makes it the main
    /// address (`main`) or an alternative. A publication the server refuses or that fails answers with its own refusal
    /// or failure, so a taken address reads "That address is already taken." and an invalid one "That address is not
    /// valid.", never "Fabric could not save this on your Mac" (second audit S9).
    package static func publishThenSet(_ alias: RoomAlias, main: Bool, known: Bool, in room: RoomId, admin: RoomSettingsAdmin) async -> AdminEditOutcome {
        if !known {
            let published = await admin.publish(alias, in: room)
            guard case .queued(let change) = published else {
                return published
            }
            switch await admin.follow(change) {
            case .accepted: break
            case .failed(let failure): return .failed(failure)
            case .withdrawn, .stoppedWaiting: return .failed(.connection(.cancelled))
            }
        }
        return await admin.editAddresses(main ? .setMain(alias) : .addAlternative(alias), in: room)
    }

    /// Asks before removing `alias` from the room's alternatives.
    private func confirmRemoval(of alias: RoomAlias, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let question = Confirmation(
            message: L10n.roomAdminRemoveAddressQuestion(address: alias.rawValue), detail: L10n.roomAdminRemoveAddressDetail(),
            confirmTitle: L10n.roomAdminRemove(), destructive: true)
        ask(about: room, of: session.surface.key, details: true) { session.ui.confirm(question, on: detailsQuestionWindow, answer: $0) } answer: { [weak self] answer in
            guard case .confirmed = answer, let self else {
                return
            }
            let admin = session.surface.admin.roomSettings
            self.settle(tab: tab, room: room, session: session) {
                await admin.editAddresses(.removeAlternative(alias), in: room)
            }
        }
    }

    // MARK: Banned People

    /// The newest `limit` bans of `room` (3.18.8: the card pages `RoomFacts.bannedMembers`, newest ban first), and
    /// whether more follow; nil when the store cannot be read.
    nonisolated static func bannedPeople(
        of room: RoomId, for user: UserId, from start: BannedPagePosition = .first, limit: Int, readers: ReaderPool
    ) async -> BannedPeople? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> BannedPeople in
                let facts = RoomFacts(account: user)
                var members: [BannedMember] = []
                var position = start
                while true {
                    let page = try facts.bannedMembers(of: room, from: position, size: BannedPageSize(clamping: limit - members.count), in: snapshot)
                    members += page.members
                    switch page.continuation {
                    case .end:
                        return BannedPeople(members: members, next: nil)
                    case .more(let cursor):
                        guard members.count < limit else {
                            return BannedPeople(members: members, next: cursor)
                        }
                        position = .after(cursor)
                    }
                }
            }.value
        } catch {
            Log.ui.error("a room's bans could not be read: \(cases: error)")
            return nil
        }
    }

    /// Replaces only Banned People, keeping the other cards and their controls in place.
    private func showBannedPeople(_ presentation: RoomAdminCardsPresentation, in tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard let banned = presentation.bans else { return }
        let actions = RoomAdminActions()
        let card = bannedCard(banned, actions: actions, presentation: presentation, tab: tab, room: room, session: session)
        presentation.show(.bans, cards: [card], actions: actions)
        tab.appendix = presentation.cards
    }

    /// Appends the next page of bans to the visible list. Only the outstanding request owns the footer.
    private func readMoreBans(in tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard let presentation = tab.adminActions as? RoomAdminCardsPresentation, !presentation.bansPaging,
            let cursor = presentation.bans?.next, self.session === session, details.room == room
        else { return }
        presentation.bansPaging = true
        presentation.banPageFailed = false
        showBannedPeople(presentation, in: tab, room: room, session: session)
        let user = session.surface.account.userId
        let readers = session.surface.readers
        session.ui.spawn { [weak self, weak tab, weak session, weak presentation] _ in
            let next = await Self.bannedPeople(of: room, for: user, from: .after(cursor), limit: BannedPeople.pageStep, readers: readers)
            guard let self, let tab, let session, let presentation, self.session === session, self.details.room == room,
                tab.adminActions === presentation, let current = presentation.bans
            else { return }
            presentation.bansPaging = false
            if current.next == cursor, let next {
                let visible = Set(current.members.map(\.user))
                presentation.bans = BannedPeople(members: current.members + next.members.filter { !visible.contains($0.user) }, next: next.next)
                presentation.bannedLimit += BannedPeople.pageStep
            } else if current.next == cursor {
                presentation.banPageFailed = true
            }
            self.showBannedPeople(presentation, in: tab, room: room, session: session)
        }
    }

    /// All Unban inputs share this guard, including actions created before the row changed.
    private func unbanFromSettings(_ user: UserId, in tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard self.session === session, details.room == room, self.details.sheet?.settings === tab,
            let presentation = tab.adminActions as? RoomAdminCardsPresentation,
            presentation.bans?.members.contains(where: { $0.user == user }) == true
        else { return }
        let banned = presentation.bans?.members.first { $0.user == user }
        let name: UserText? = if case .known(let known)? = banned?.name { known } else { nil }
        moderate(user, .unban, reason: UserText(""), in: room, name: name, started: {
            self.showBannedPeople(presentation, in: tab, room: room, session: session)
        }) { [weak self, weak session] accepted in
            guard let self else { return }
            guard let session, self.session === session, self.details.room == room,
                let tab = self.details.sheet?.settings as? RoomSettingsTabController, let presentation = tab.adminActions as? RoomAdminCardsPresentation
            else { return }
            if accepted, let banned = presentation.bans {
                presentation.bansRevision &+= 1
                presentation.bans = BannedPeople(members: banned.members.filter { $0.user != user }, next: banned.next)
            }
            self.showBannedPeople(presentation, in: tab, room: room, session: session)
        }
    }

    /// Room Settings › Moderation's Banned People card (3.18.8): each banned person, newest ban first, with the ban's
    /// reason when it states one and who banned them on which day, and Unban where the room's rules let the account
    /// lift that ban now (`RoomCapabilities.unban`: the ban and kick levels, and more power than the person); Show More
    /// while older bans follow; "No one is banned." without any. Unban asks nothing (it can be undone) and goes through
    /// the window's one moderation path (`moderate`), which reads the rules again and says a refusal; the row leaves
    /// once the server's member event arrives (`RoomSettingsWatch`). Its handlers hold the window weakly and nothing
    /// else, as every card's do.
    private func bannedCard(
        _ banned: BannedPeople, actions: RoomAdminActions, presentation: RoomAdminCardsPresentation,
        tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> NSView {
        let capabilities = details.facts?.capabilities
        let now = TimeFormatter.date(of: parts.echoClock.now())
        var rows: [SettingsRow] = []
        var handlers: [@MainActor () -> Void] = []
        for member in banned.members {
            let name: UserText =
                switch member.name {
                case .known(let text): text
                case .notStated: UserText(member.user.rawValue)
                }
            let by = memberName(of: member.bannedBy)
            let date = TimeFormatter.date(of: member.bannedAt)
            let shown = Self.banDay(date, now: now, month: .abbreviated)
            let spokenDay = Self.banDay(date, now: now, month: .wide)
            var lines: [String] = []
            let spoken: String
            switch member.reason {
            case .stated(let reason):
                lines.append(reason)
                spoken = L10n.roomAdminBannedSpokenReason(name: name, by: UserText(by), date: spokenDay, reason: UserText(reason))
            case .none:
                spoken = L10n.roomAdminBannedSpoken(name: name, by: UserText(by), date: spokenDay)
            }
            lines.append(L10n.roomAdminBannedBy(name: UserText(by), date: shown))
            let subject = DetailsModerationSubject(account: session.surface.key, room: room, user: member.user)
            let pending = details.pendingModerations.contains(subject)
            let mayUnban = !pending && capabilities?.unban(member.user) == .allowed
            rows.append(
                .person(
                    SettingsPersonRow(
                        user: member.user.rawValue, name: name, lines: lines, spoken: spoken,
                        button: mayUnban ? (L10n.moderationUnbanConfirm(), #selector(RoomAdminActions.fire(_:))) : nil,
                        avatars: session.avatars, room: room, progress: pending ? FormsCopy.unbanPending : nil)))
            if mayUnban {
                let person = member.user
                handlers.append { [weak self, weak tab, weak session] in
                    guard let self, let tab, let session else { return }
                    self.unbanFromSettings(person, in: tab, room: room, session: session)
                }
            }
        }
        if banned.members.isEmpty {
            rows.append(.note(L10n.roomAdminNoOneBanned()))
        }
        if presentation.bansPaging {
            let words = FormKit.label(FormsCopy.moreBansPending, font: FormKit.metaFont, ink: .metaText)
            rows.append(.status(AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: words)))
        } else if banned.next != nil {
            let load: @MainActor () -> Void = { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else { return }
                self.readMoreBans(in: tab, room: room, session: session)
            }
            if presentation.banPageFailed {
                let refusal = FormWeatherLine(
                    FormsCopy.moreBansUnavailable, buttonTitle: FormsCopy.tryAgain, target: actions, action: #selector(RoomAdminActions.fire(_:)))
                rows.append(.status(refusal))
                handlers.append(load)
            } else {
                rows.append(.action(symbol: nil, title: L10n.detailsShowMore(), action: #selector(RoomAdminActions.fire(_:))))
                handlers.append(load)
            }
        }
        return adminCard(L10n.roomAdminBannedTitle(), rows: rows, handlers: handlers, actions: actions)
    }

    /// The day of a ban as Banned People words it (D18): the month and day this year, with the year before it; the
    /// month `month` long (abbreviated on screen, wide for VoiceOver).
    nonisolated static func banDay(_ date: Date, now: Date, month: Date.FormatStyle.Symbol.Month, calendar: Calendar = .autoupdatingCurrent) -> String {
        let style = Date.FormatStyle(calendar: calendar).month(month).day()
        return calendar.isDate(date, equalTo: now, toGranularity: .year) ? date.formatted(style) : date.formatted(style.year())
    }

    // MARK: Common

    /// Runs `change`, follows it to the server's answer, says a refusal or failure, and reads the cards again. `change`
    /// is recorded first (`runAdminEdit`), so it waits for the server only where the act cannot be recorded before the
    /// server answered (a new address, published before the room names it).
    func settle(tab: RoomSettingsTabController, room: RoomId, session: AccountSession, _ change: sending @escaping @MainActor () async -> AdminEditOutcome) {
        runAdminEdit(change, in: session) { [weak self, weak tab, weak session] in
            guard let self, let tab, let session else {
                return
            }
            self.loadRoomAdmin(into: tab, room: room, session: session)
        }
    }

    /// Runs the room edit `change` for `session`'s account, follows it until the server took it, says a refusal or a
    /// failure in the window, then runs `done`. Holds neither the session nor a card: `done` decides what it keeps.
    /// `change` is the record of a confirmed act: it queues the edit, asking the server nothing, and runs as a record the
    /// quit waits for and never cancels (`AccountUIScope.record(_:then:)`), so an edit confirmed in the instant before
    /// Quit stays queued for the next owner; the follow is ordinary work, which the quit cancels.
    func runAdminEdit(
        _ change: sending @escaping @MainActor () async -> AdminEditOutcome, in session: AccountSession, then done: @escaping @MainActor () -> Void
    ) {
        let admin = session.surface.admin.roomSettings
        session.ui.record(change) { [weak self] ui, outcome in
            await self?.follow(outcome, through: admin, in: ui)
            done()
        }
    }

    /// Follows the queued `outcome` until the server took it and says a refusal or a failure in the window.
    private func follow(_ outcome: AdminEditOutcome, through admin: RoomSettingsAdmin, in ui: AccountUIScope) async {
        let end: CommandEnd
        switch outcome {
        case .queued(let queued): end = await admin.follow(queued)
        case .refused: end = .failed(.storage)
        case .failed(let failure): end = .failed(failure)
        }
        switch (outcome, end) {
        case (.refused(.serverACL(.wouldShutOutOwnServer)), _): ui.inform(L10n.roomAdminOwnServerShutOut(), on: detailsQuestionWindow)
        case (.refused(.addresses(.invalidAlias)), _): ui.inform(RoomAdminCopy.invalidAddress, on: detailsQuestionWindow)
        case (.refused, _): ui.inform(L10n.roomAdminRefused(), on: detailsQuestionWindow)
        case (_, .failed(let failure)): ui.inform(RoomAdminCopy.failure(failure), on: detailsQuestionWindow)
        case (_, .accepted), (_, .withdrawn), (_, .stoppedWaiting): break
        }
    }

    /// Runs `apply`, which gives `user` the role `choice`, once the person agreed to what it does to their own standing
    /// (3.13.5): giving someone the account's own level, or lowering the account's own, is a change the account cannot
    /// undo itself, so it is asked about first, with the role's name on the button; any other change runs at once. The one
    /// question of the member menu's Role › and of Room Settings' Roles card. Cancel changes nothing.
    func confirmLevelChange(
        of user: UserId, to choice: RoomAdminChoice, own: EffectivePower, in session: AccountSession, on window: NSWindow?,
        then apply: @escaping @MainActor () -> Void
    ) {
        let question: Confirmation
        switch RoomAdminWords.ownLevelEffect(giving: choice.level, to: user, account: session.surface.account.userId, own: own) {
        case .none:
            apply()
            return
        case .sharesOwnLevel:
            question = Confirmation(
                message: L10n.roomAdminSameLevelQuestion(), detail: L10n.roomAdminSameLevelDetail(name: UserText(memberName(of: user))),
                confirmTitle: L10n.roomAdminSameLevelConfirm(role: choice.title))
        case .lowersOwnLevel:
            question = Confirmation(
                message: L10n.roomAdminLowerOwnQuestion(), detail: L10n.roomAdminLowerOwnDetail(role: choice.title),
                confirmTitle: L10n.roomAdminLowerOwnConfirm())
        }
        session.ui.confirm(question, on: detailsQuestionWindow) { answer in
            guard case .confirmed = answer else {
                return
            }
            apply()
        }
    }

    /// Gives `user` the power level `level` in `room`: the role change of Room Settings' Roles card and of the member
    /// menu's Role ›, judged again by the room's rules as it is queued. The member list's role moves on the echo.
    func setRole(of user: UserId, to level: Int64, in room: RoomId) {
        guard let session, let level = try? PowerLevel(level) else {
            return
        }
        let admin = session.surface.admin.roomSettings
        runAdminEdit({ await admin.setLevel(.user(user), to: level, in: room) }, in: session) {}
    }

    /// A card titled `title` of `rows`, each Edit, Change, Remove or Add of it running the next of `handlers` in order.
    func adminCard(
        _ title: String, rows: [SettingsRow], handlers: [@MainActor () -> Void], actions: RoomAdminActions, readOnly: Bool = false,
        footer: NSView? = nil
    ) -> NSView {
        let card = SettingsCardView(rows: rows, target: actions, readOnly: readOnly)
        card.setAccessibilityLabel(title)
        let buttons = Self.buttons(in: card).filter { $0.action == #selector(RoomAdminActions.fire(_:)) }
        for (button, handler) in zip(buttons, handlers) {
            button.tag = actions.add(handler)
        }
        let heading = FormKit.label(title, font: FabricFont.font(size: AppKitSettingsCardSection.titleSize, weight: .bold, design: .standard), ink: .bodyText)
        return AppKitSettingsCardSection.make(title: heading, card: card, footer: footer)
    }

    /// Every button under `view`, depth first in subview order: the order of the card's rows.
    private static func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { child in [child as? NSButton].compactMap(\.self) + buttons(in: child) }
    }

    /// The name the open details give `user`, else the ID.
    private func memberName(of user: UserId) -> String {
        details.feed?.shown?.groups.flatMap(\.members).first { $0.id == user }?.name ?? user.rawValue
    }
}

/// The original top-to-bottom order of the administration groups.
private enum RoomAdminSection: CaseIterable, Hashable {
    /// Canonical and alternative room addresses.
    case addresses
    /// The room's directory visibility.
    case directory
    /// Permissions and Roles share one store read.
    case permissions
    /// Banned People.
    case bans
    /// The server access control list.
    case acl
    /// The optional policy server.
    case policy
    /// The room version and upgrade.
    case upgrade

    /// Visible names during the wait and on a read failure.
    var titles: [String] {
        switch self {
        case .addresses: [L10n.roomAdminAddressesTitle()]
        case .directory: [L10n.roomAdminDirectoryTitle()]
        case .permissions: [L10n.roomAdminPermissionsTitle(), L10n.roomAdminRolesTitle()]
        case .bans: [L10n.roomAdminBannedTitle()]
        case .acl: [L10n.roomAdminBlockedServersTitle()]
        case .policy: [L10n.roomAdminPolicyTitle()]
        case .upgrade: [L10n.roomUpgradeTitle()]
        }
    }
}

/// One administration load's place, kept on the main actor while its reads answer off it.
@MainActor
private final class RoomAdminLoadProgress {
    /// The window controller that started the load.
    weak var owner: MainWindowController?
    /// The Room Settings tab the cards go into.
    weak var tab: RoomSettingsTabController?
    /// The account the load reads for.
    weak var session: AccountSession?
    /// The sections that have not answered yet.
    var waiting = Set(RoomAdminSection.allCases.filter { $0 != .directory })
    /// Whether the open details heard of the first answer.
    var presented = false

    /// A load by `owner` into `tab` for `session`, none of which it keeps alive.
    init(owner: MainWindowController, tab: RoomSettingsTabController, session: AccountSession) {
        self.owner = owner
        self.tab = tab
        self.session = session
    }
}

/// One answer in the concurrent administration reads.
nonisolated private enum RoomAdminSectionResult: Sendable {
    /// The grace period expired before every read finished.
    case loading
    /// The room's addresses.
    case addresses(AdminStoreReading<RoomAddresses>)
    /// Permissions and Roles.
    case permissions(AdminStoreReading<RoomPermissions>)
    /// The bans shown, or a failed read.
    case bans(BannedPeople?)
    /// The server access control list.
    case acl(AdminStoreReading<ServerACLDisplay>)
    /// The policy server and whether the room supports it.
    case policy(PolicyServerSetting)
    /// The room's version and upgrade.
    case upgrade(RoomUpgradePlanReading)

    /// The group whose visible cards this reply can change.
    @MainActor var section: RoomAdminSection? {
        switch self {
        case .addresses: .addresses
        case .permissions: .permissions
        case .bans: .bans
        case .acl: .acl
        case .policy: .policy
        case .upgrade: .upgrade
        case .loading: nil
        }
    }
}

/// What a named card can say before its ordinary content is available.
private enum RoomAdminSectionStatus {
    /// The display grace period has elapsed.
    case loading
    /// The store confirmed that the section has no items.
    case empty
    /// The read failed, so the card provides Try Again.
    case unavailable
}

/// Retains the unchanged cards and their targets as other groups finish or the room rereads them.
@MainActor
private final class RoomAdminCardsPresentation {
    /// The views and action target for each rendered group.
    private var groups: [RoomAdminSection: (cards: [NSView], actions: RoomAdminActions)] = [:]

    /// The bans beneath Moderation and the cursor for their next page.
    var bans: BannedPeople?
    /// The first read after a membership update includes every page already requested.
    var bannedLimit = BannedPeople.pageStep
    /// Bans already confirmed to be lifted cannot return in a snapshot read before their membership update.
    var bansRevision = 0
    /// A second page read cannot start while the first waits.
    var bansPaging = false
    /// A failed page leaves the visible rows in place and changes the footer to Retry.
    var banPageFailed = false

    /// The currently rendered cards in the Settings tab's established order.
    var cards: [NSView] { RoomAdminSection.allCases.flatMap { groups[$0]?.cards ?? [] } }

    /// A displayed group stays readable while it refreshes.
    func hasCards(_ section: RoomAdminSection) -> Bool { !(groups[section]?.cards.isEmpty ?? true) }

    /// Replaces a single group and keeps its handlers alive with it.
    func show(_ section: RoomAdminSection, cards: [NSView], actions: RoomAdminActions) {
        groups[section] = (cards, actions)
    }
}

/// The target of the admin cards' buttons: each button's tag names its handler.
@MainActor
final class RoomAdminActions: NSObject {
    /// The handlers, by tag.
    private var handlers: [@MainActor () -> Void] = []

    /// Keeps `handler`; returns its tag.
    func add(_ handler: @escaping @MainActor () -> Void) -> Int {
        handlers.append(handler)
        return handlers.count - 1
    }

    /// A button of the cards was pressed.
    @objc func fire(_ sender: NSButton) {
        guard handlers.indices.contains(sender.tag) else {
            return
        }
        handlers[sender.tag]()
    }
}

/// The bans Banned People shows.
struct BannedPeople: Sendable {
    /// How many more bans each Show More lists.
    static let pageStep = 100
    /// The banned members, newest ban first.
    let members: [BannedMember]
    /// Where the next read starts, when older bans follow.
    let next: BannedCursor?
}

/// One choice of a level, by its words.
struct RoomAdminChoice {
    /// What the menu says.
    let title: String
    /// The level.
    let level: Int64
}

/// One row of the Permissions overview.
struct RoomAdminPermissionLine {
    /// What the action is.
    let title: String
    /// The directly editable policy; grouped policies come from multiple targets.
    let target: PermissionTarget?
    /// The current level.
    let level: Int64
    /// The separate levels when the room has a mixed policy.
    var explanation: String? = nil
}

/// A policy whose current and available values can be edited.
private struct RoomAdminPermissionEdit {
    /// The menu label.
    let title: String
    /// The command's target.
    let target: PermissionTarget
    /// The current value at the time of presentation.
    let current: Int64
    /// The presets the room permits.
    let choices: [RoomAdminChoice]
}

/// The words of levels, as Slack-style roles.
enum RoomAdminWords {
    /// The actions the Permissions card lists, with their levels in `levels`.
    static func permissionLines(of levels: RoomPowerLevels) -> [RoomAdminPermissionLine] {
        var lines: [RoomAdminPermissionLine] = [
            RoomAdminPermissionLine(title: FormsCopy.permissionDefaultRole, target: .action(.scalar(.usersDefault)), level: levels.usersDefault),
            RoomAdminPermissionLine(title: L10n.roomAdminSendMessages(), target: .action(.scalar(.eventsDefault)), level: levels.eventsDefault),
            RoomAdminPermissionLine(title: L10n.roomAdminChangeSettings(), target: .action(.scalar(.stateDefault)), level: levels.stateDefault),
            RoomAdminPermissionLine(title: L10n.roomAdminInvite(), target: .action(.scalar(.invite)), level: levels.invite),
            RoomAdminPermissionLine(title: L10n.roomAdminRemovePeople(), target: .action(.scalar(.kick)), level: levels.kick),
            RoomAdminPermissionLine(title: L10n.roomAdminBanPeople(), target: .action(.scalar(.ban)), level: levels.ban),
            RoomAdminPermissionLine(title: L10n.roomAdminDeleteOthers(), target: .action(.scalar(.redact)), level: levels.redact),
            RoomAdminPermissionLine(title: L10n.roomAdminNotifyEveryone(), target: .action(.roomNotification), level: levels.notifications["room"] ?? 50),
        ]
        if let name = try? EventType("m.room.name"), let photo = try? EventType("m.room.avatar") {
            let nameLevel = levels.events[name] ?? levels.stateDefault
            let photoLevel = levels.events[photo] ?? levels.stateDefault
            let explanation = nameLevel == photoLevel ? nil : FormsCopy.permissionNameAndPhotoDetail(
                name: permission(nameLevel, levels: levels), photo: permission(photoLevel, levels: levels))
            lines.append(RoomAdminPermissionLine(title: FormsCopy.permissionNameAndPhoto, target: nil, level: nameLevel, explanation: explanation))
        }
        if let type = try? EventType("m.room.power_levels") {
            lines.append(
                RoomAdminPermissionLine(title: L10n.roomAdminChangePermissions(), target: .action(.event(type)), level: levels.events[type] ?? levels.stateDefault))
        }
        return lines
    }

    /// The standard default membership level before custom overrides.
    static var defaultRoleChoices: [RoomAdminChoice] {
        [
            RoomAdminChoice(title: L10n.roomAdminRoleMember(), level: 0),
            RoomAdminChoice(title: L10n.roomAdminRoleModerator(), level: 50),
            RoomAdminChoice(title: L10n.roomAdminRoleAdmin(), level: 100),
        ]
    }

    /// The starting role uses the literal value, including a nonstandard default.
    static func defaultRole(_ level: Int64) -> String {
        defaultRoleChoices.first { $0.level == level }?.title ?? L10n.roomAdminCustomLevel(level: Int(clamping: level))
    }

    /// Everyone, Moderators and admins, Admins only.
    static func permissionChoices(levels: RoomPowerLevels) -> [RoomAdminChoice] {
        [
            RoomAdminChoice(title: L10n.roomAdminEveryone(), level: levels.usersDefault),
            RoomAdminChoice(title: L10n.roomAdminModeratorsAndAdmins(), level: 50),
            RoomAdminChoice(title: L10n.roomAdminAdminsOnly(), level: 100),
        ]
    }

    /// What giving `user` `level` does to the account's own standing (`account`, with power `own`), which the account
    /// could not undo itself: another person at exactly the account's level can no longer be lowered by it, and the account
    /// cannot raise its own level again. A version 12 creator stands above every level, so neither applies to one.
    static func ownLevelEffect(giving level: Int64, to user: UserId, account: UserId, own: EffectivePower) -> OwnLevelEffect {
        guard case .level(let ownLevel) = own else {
            return .none
        }
        if user == account {
            return level < ownLevel ? .lowersOwnLevel : .none
        }
        return level == ownLevel ? .sharesOwnLevel : .none
    }

    /// Admin, Moderator, Member.
    static func roleChoices(levels: RoomPowerLevels) -> [RoomAdminChoice] {
        [
            RoomAdminChoice(title: L10n.roomAdminRoleAdmin(), level: 100),
            RoomAdminChoice(title: L10n.roomAdminRoleModerator(), level: 50),
            RoomAdminChoice(title: L10n.roomAdminRoleMember(), level: levels.usersDefault),
        ]
    }

    /// Who an action at `level` is open to.
    static func permission(_ level: Int64, levels: RoomPowerLevels) -> String {
        switch level {
        case ...levels.usersDefault: L10n.roomAdminEveryone()
        case 50: L10n.roomAdminModeratorsAndAdmins()
        case 100: L10n.roomAdminAdminsOnly()
        default: L10n.roomAdminCustomLevel(level: Int(clamping: level))
        }
    }

    /// The role of a person at `level`.
    static func role(_ level: Int64, levels: RoomPowerLevels) -> String {
        switch level {
        case 100: L10n.roomAdminRoleAdmin()
        case 50: L10n.roomAdminRoleModerator()
        case ...levels.usersDefault: L10n.roomAdminRoleMember()
        default: L10n.roomAdminCustomLevel(level: Int(clamping: level))
        }
    }
}

/// What a role change does to the account's own standing in the room (`RoomAdminWords.ownLevelEffect`).
enum OwnLevelEffect: Equatable {
    /// Nothing the account could not undo.
    case none
    /// Another person gets the account's own level, so the account can no longer lower them.
    case sharesOwnLevel
    /// The account lowers its own level, which it cannot raise again itself.
    case lowersOwnLevel
}
