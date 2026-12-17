import AppKit
import ApplicationServices
import Carbon
import SwiftUI

final class SwitcherApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let defaults = UserDefaults.standard
    private let preferences = SwitchingPreferences(defaults: .standard)
    private lazy var layouts = NativeLayouts()
    private let mascot = SimbaIconAnimator()
    private static let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory,
        in: .userDomainMask)[0].appendingPathComponent("OTC Switcher", isDirectory: true)
    private let wordList = WordExclusions(fileURL: supportDirectory.appendingPathComponent("Exclusions.txt"))
    private let overrides = WordOverrides(defaults: .standard)
    private var settingsWindow: NSWindow?
    private lazy var settingsModel = SettingsModel(
        preferences: preferences,
        readLayouts: { [unowned self] in (self.layouts.inSystemOrder, self.selected) },
        toggleLayout: { [unowned self] in self.toggleLayout($0) },
        readWords: { [unowned self] in (self.wordList.entries, self.overrides.entries) },
        editWords: { [unowned self] in try self.editWord($0) },
        didChange: { [weak self] in self?.preferencesChanged() }
    )
    private let wordQueue = DispatchQueue(label: "com.otcsoft.switcher.exclusions", qos: .utility)
    private lazy var controller = CorrectionController(layouts: layouts)
    private lazy var monitor = KeyboardMonitor { [weak self] action, pid in self?.handle(action, pid: pid) }
    private let menu = NSMenu()
    private var item: NSStatusItem!
    private var focusedApp: NSRunningApplication?
    private var lastExternalApp: NSRunningApplication?
    private var activePolicy = AppSwitchingPolicy()
    private var permissionTimer: Timer?
    private var menuTracking = false
    private var feedback: String?

    private var grant = EditorGrant.none
    private var access = SwitcherAccess.disabled
    private var guidingSetup = false
    private lazy var accessOffers = AppAccessOffers(defaults: defaults)
    private var pendingOffer: DispatchWorkItem?
    private var missingTarget: AccessTarget?

    private var currentEditor: Bool {
        guard grant.allows(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) else { return false }
        guard let app = focusedApp, app.processIdentifier != getpid(), app.bundleIdentifier != nil else { return false }
        return FocusedEditor.keyboardApplication()?.processIdentifier == app.processIdentifier
    }
    private var selected: Set<String> {
        let available = layouts.inSystemOrder
        if let ids = defaults.stringArray(forKey: "selectedLayouts") {
            let sources = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0.language) })
            var languages = Set<String>()
            var active = Set<String>()
            for id in ids {
                guard let language = sources[id], languages.insert(language).inserted else { continue }
                active.insert(id)
                if active.count == 5 { break }
            }
            return active
        }
        // Pick at most one input source per language, preferring the active variant.
        let currentID = layouts.current()?.id
        let ordered = available.filter { $0.id == currentID } + available.filter { $0.id != currentID }
        var languages = Set<String>()
        let availableByLanguage = ordered.filter { languages.insert($0.language).inserted }
        let ids = Set(availableByLanguage.prefix(5).map(\.id))
        if availableByLanguage.count > 5 {
            // Keep the chosen five when the user visits the sixth system layout.
            preferences.saveLayouts(ids)
        }
        return ids
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferences.prepareLayoutSetup()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        mascot.setMenuStyle(preferences.menuBarIconStyle)
        mascot.attach(to: item.button)
        layouts.onSourceSelected = { [weak self] previous, current in
            self?.mascot.didSelectSource(from: previous, to: current)
        }
        item.menu = menu
        menu.delegate = self
        menu.autoenablesItems = false
        controller.isCurrentApp = { [weak self] in self?.currentEditor == true }
        controller.isLearnedExclusion = { [weak self] word in self?.wordList.contains(word) == true }
        controller.overrideForWord = { [weak self] word in self?.overrides.match(word) }
        controller.shouldLearnManualWords = { [weak self] in self?.defaults.bool(forKey: "rememberKeptWords") == true }
        controller.onKeptManualWord = { [weak self] word in
            guard let self, self.defaults.bool(forKey: "rememberKeptWords") else { return }
            self.remember(word)
        }
        monitor.onRealInput = { [weak self] in self?.controller.noteRealInput() }
        monitor.ignorePointer = { [weak self] in
            guard let self else { return false }
            if self.menuTracking { return true }
            guard self.item.isVisible, let button = self.item.button, let window = button.window else { return false }
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            return rect.contains(NSEvent.mouseLocation)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(activated(_:)),
                              name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(interrupt),
                              name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(interrupt),
                              name: NSWorkspace.willSleepNotification, object: nil)
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(sourceChanged(_:)),
                           name: .init(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
                           suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(sourcesChanged),
                           name: .init(kTISNotifyEnabledKeyboardInputSourcesChanged as String), object: nil)
        sync()
        if preferences.choosingFirstLayouts {
            showSettings()
        } else {
            offerInitialAccessSetup()
        }
        permissionTimer = .scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            self?.sync()
        }
        permissionTimer?.tolerance = 1
        AppUpdater.shared.start { [weak self] in self?.settingsWindow != nil }
    }

    // Let people choose languages and finish dictionary prompts before opening System Settings.
    private func offerInitialAccessSetup() {
        guard access.needsSetup, !defaults.bool(forKey: "shownAccessSetup") else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settingsWindow == nil else { return }
            self.showAccessSetup()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if access.needsSetup && settingsWindow == nil && !preferences.choosingFirstLayouts {
            showAccessSetup()
        } else { showSettings() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        pendingOffer?.cancel()
        permissionTimer?.invalidate()
        monitor.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func interrupt() {
        monitor.contextChanged()
        controller.contextChanged()
    }
    @objc private func sourceChanged(_ notification: Notification) {
        // Capture the source before the deferred editor callback. A focus
        // change can leave that callback without an active editor.
        if preferences.mode != .disabled { layouts.observeCurrent() }
        mascot.inputSourceChanged()
        DispatchQueue.main.async { [weak self] in self?.controller.inputSourceChanged() }
    }
    @objc private func sourcesChanged() {
        layouts.refresh()
        monitor.contextChanged()
        sync(resetContext: true)
        refreshSettings()
    }
    @objc private func activated(_ notification: Notification) { sync() }

    private func handle(_ action: KeyboardAction, pid: pid_t) {
        // The monitor has just verified this PID; activation can follow its first keystroke.
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid else { return }
        if !grant.allows(front.bundleIdentifier) {
            if focusedApp?.processIdentifier != pid { sync() }
            guard grant.allows(front.bundleIdentifier) else { return }
        }
        guard let owner = FocusedEditor.keyboardApplication(), grant.allows(owner.bundleIdentifier) else { return }
        if focusedApp?.processIdentifier != owner.processIdentifier { sync() }
        guard activePolicy.manual, focusedApp?.processIdentifier == owner.processIdentifier else { return }
        controller.handle(action)
    }

    private func sync(resetContext: Bool = false) {
        let mode = preferences.mode
        let visible = preferences.showInMenuBar
        if item.isVisible != visible { item.isVisible = visible }
        mascot.setMenuStyle(preferences.menuBarIconStyle)
        let workspaceApp = NSWorkspace.shared.frontmostApplication
        let currentGrant = mode == .disabled ? EditorGrant.none : EditorGrant.current(for: workspaceApp?.bundleIdentifier)
        // A live tap can lose its keyboard events when full access is revoked.
        // Recreate it once so the startup mask check runs under the new grant.
        if grant == .all && currentGrant != .all { monitor.stop() }
        let previousTarget = missingTarget?.id
        missingTarget = workspaceApp.flatMap { AccessTarget.missing(in: $0, grant: currentGrant) }
        grant = missingTarget == nil ? currentGrant : .restricted
        let accessibility = grant.allows(workspaceApp?.bundleIdentifier)
        let frontmost = accessibility ? FocusedEditor.keyboardApplication() : workspaceApp
        let focusChanged = focusedApp?.processIdentifier != frontmost?.processIdentifier
        focusedApp = frontmost
        monitor.focusChanged(to: workspaceApp?.processIdentifier)
        let external = frontmost.flatMap { $0.processIdentifier != getpid() && $0.bundleIdentifier != nil ? $0 : nil }
        if let external { lastExternalApp = external }
        let displayedApp = external?.bundleIdentifier ?? lastExternalApp?.bundleIdentifier
        if mode == .disabled {
            mascot.setRestingPose(.disabled)
        } else if grant == .restricted || (mode == .automatic && displayedApp.map { !preferences.allowsAutomatic(in: $0) } == true) {
            mascot.setRestingPose(.filtered)
        } else {
            mascot.setRestingPose(.awake)
        }
        if focusChanged && external != nil && mode != .disabled {
            layouts.refreshOrder()
            wordQueue.async { [wordList] in wordList.reload() }
        }
        let ids = mode == .disabled ? [] : selected
        let hotkey = Hotkey.current
        let permitted = accessibility && grant.allows(external?.bundleIdentifier)
        monitor.configure(hotkey: hotkey, manualEnabled: permitted && ids.count >= 2 && external != nil)
        if accessibility {
            if !monitor.isRunning { _ = monitor.start() }
        } else if monitor.hasTap { monitor.stop() }
        access = .resolve(disabled: mode == .disabled, grant: grant, running: monitor.isRunning,
                          custom: hotkey.isCustom, canListen: CGPreflightListenEventAccess())
        if focusChanged || access != .limited || previousTarget != missingTarget?.id {
            pendingOffer?.cancel()
            pendingOffer = nil
        }
        if let target = missingTarget, let external { scheduleAccessOffer(for: external, target: target) }
        if guidingSetup && access != .editor && access != .limited {
            guidingSetup = false
            if access.shouldGuideToInput { SwitcherAccess.Pane.input.open() }
        }
        controller.skipAfterLeftArrow = defaults.object(forKey: "skipAfterLeftArrow") as? Bool ?? true
        let policy = preferences.policy(for: external?.bundleIdentifier, selected: ids)
        if !focusChanged && policy != activePolicy { monitor.contextChanged() }
        activePolicy = policy
        let enabled = permitted && monitor.isRunning && policy.manual
        controller.configure(selected: ids, automatic: policy.automatic, enabled: enabled,
                             focusChanged: focusChanged || resetContext)
        if focusChanged, let target = policy.focusLayout, permitted, currentEditor,
           !IsSecureEventInputEnabled(), layouts.current()?.id != target { _ = layouts.select(target) }
        let state: String
        if mode == .disabled { state = L10n.text("Disabled") }
        else if access.needsSetup || access == .limited { state = access.title }
        else if ids.count < 2 { state = L10n.text("Choose layouts") }
        else if mode == .automatic && !policy.automatic && external != nil { state = L10n.text("Manual in this app") }
        else { state = mode.title }
        item.button?.title = access.needsSetup ? "!" : ""
        item.button?.toolTip = L10n.format("Simba Switcher · %@", state)
        item.button?.setAccessibilityLabel(L10n.format("Simba Switcher, %@", state))
    }

    func menuWillOpen(_ menu: NSMenu) { menuTracking = true }
    func menuDidClose(_ menu: NSMenu) { menuTracking = false }
    func menuNeedsUpdate(_ menu: NSMenu) {
        sync()
        menu.removeAllItems()
        let mode = preferences.mode
        if let target = missingTarget {
            add(L10n.format("Set up access for %@…", target.name), #selector(retryAccess), to: menu)
            menu.addItem(.separator())
        }
        if access.needsSetup {
            if access == .reconnect {
                add(L10n.text("Reconnect keyboard monitor"), #selector(reconnect), to: menu)
            }
            add(access == .reconnect ? L10n.text("Accessibility setup help") : access.title,
                #selector(showAccessSetup), to: menu)
            add(SwitcherAccess.controlTitle, #selector(accessibilitySettings), to: menu)
            if access.shouldGuideToInput {
                add(L10n.text("Open Input Monitoring Settings…"), #selector(inputSettings), to: menu)
            }
            menu.addItem(.separator())
        }
        if let feedback {
            add(L10n.text(feedback), nil, to: menu)
        }
        if access == .ready {
            add(controller.manualStatus.map { L10n.format("Last action · %@", L10n.text($0)) }
                ?? L10n.format("Waiting for %@", Hotkey.current.title), nil, to: menu)
        }
        let selectedIDs = selected
        let enabled = access == .ready && activePolicy.manual && currentEditor
        add(L10n.format("Cycle selection or last word    %@", Hotkey.current.title), #selector(performToggle), to: menu, enabled: enabled)
        add(L10n.text("Undo last replacement"), #selector(performUndo), to: menu, enabled: enabled && controller.canUndo)
        menu.addItem(.separator())
        for choice in SwitchingMode.allCases {
            add(choice.title, #selector(chooseMode(_:)), to: menu,
                value: choice.rawValue, checked: choice == mode)
        }
        appFilterMenu(in: menu)
        menu.addItem(.separator())
        add(L10n.text("Settings…"), #selector(showSettings), to: menu)
        add(L10n.text("Check for Updates…"), #selector(checkForUpdates), to: menu, enabled: AppUpdater.shared.canCheck)
        if let app = lastExternalApp, let id = app.bundleIdentifier {
            menu.addItem(.separator())
            let rules = submenu(app.localizedName ?? id, in: menu)
            for list in AppList.allCases {
                let member = preferences.members(of: list).contains(id)
                add(list == .whitelist ? L10n.text("Add to whitelist") : L10n.text("Add to blacklist"), #selector(addCurrentApp(_:)), to: rules,
                    value: [list.rawValue, id], checked: member, enabled: !member)
            }
            let preferred = submenu(L10n.text("Preferred layout"), in: rules)
            let binding = preferences.bindings[id]
            add(L10n.text("Keep current"), #selector(bind(_:)), to: preferred, value: [id], checked: binding == nil)
            for layout in layouts.inSystemOrder where selectedIDs.contains(layout.id) {
                add(layout.name, #selector(bind(_:)), to: preferred, value: [id, layout.id], checked: binding == layout.id)
            }
            if id == "com.sublimetext.4" {
                rules.addItem(.separator())
                add(L10n.text("Install or update Sublime Text support"), #selector(installSublime), to: rules)
            }
            if Self.editorSettingsURL(for: id) != nil {
                rules.addItem(.separator())
                add(L10n.text("Set Editor Accessibility Support to On…"), #selector(openEditorSettings(_:)),
                    to: rules, value: app)
            }
        }
        menu.addItem(.separator())
        add(L10n.text("Quit Simba Switcher"), #selector(quit), to: menu)
    }

    @discardableResult private func add(_ title: String, _ action: Selector?, to menu: NSMenu,
                                        value: Any? = nil, checked: Bool = false, enabled: Bool = true) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.representedObject = value
        entry.state = checked ? .on : .off
        entry.isEnabled = enabled && action != nil
        menu.addItem(entry)
        return entry
    }
    private func submenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        child.autoenablesItems = false
        entry.submenu = child
        parent.addItem(entry)
        return child
    }

    private func appFilterMenu(in parent: NSMenu) {
        let filters = submenu(L10n.text("Automatic in apps"), in: parent)
        let filter = preferences.filter
        add(L10n.text("All apps"), #selector(chooseFilter(_:)), to: filters, checked: filter == nil)
        add(L10n.text("Whitelist only"), #selector(chooseFilter(_:)), to: filters,
            value: AppList.whitelist.rawValue, checked: filter == .whitelist)
        add(L10n.text("All except blacklist"), #selector(chooseFilter(_:)), to: filters,
            value: AppList.blacklist.rawValue, checked: filter == .blacklist)
    }

    @objc private func chooseFilter(_ sender: NSMenuItem) {
        preferences.filter = (sender.representedObject as? String).flatMap(AppList.init(rawValue:))
        preferencesChanged()
    }
    @objc private func addCurrentApp(_ sender: NSMenuItem) {
        guard let data = sender.representedObject as? [String], data.count == 2,
              let list = AppList(rawValue: data[0]) else { return }
        preferences.setMembers(preferences.members(of: list).union([data[1]]), of: list)
        preferencesChanged()
    }
    @objc private func chooseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = SwitchingMode(rawValue: raw),
              preferences.mode != mode else { return }
        preferences.mode = mode
        preferencesChanged()
    }
    private func toggleLayout(_ id: String) {
        guard let chosen = layouts.installed.first(where: { $0.id == id }) else { return }
        var ids = selected
        if ids.contains(id) { ids.remove(id) }
        else {
            for layout in layouts.installed where layout.language == chosen.language { ids.remove(layout.id) }
            guard ids.count < 5 else { return }
            ids.insert(id)
        }
        preferences.saveLayouts(ids)
        sync()
    }
    @objc private func bind(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], let id = values.first else { return }
        preferences.bindings[id] = values.dropFirst().first
        preferencesChanged()
    }

    // Close the status menu first so the editor owns its accessibility focus again.
    private func act(_ undo: Bool) {
        let pid = focusedApp?.processIdentifier
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentEditor, self.activePolicy.manual, self.focusedApp?.processIdentifier == pid else { return }
            let ok = undo ? self.controller.undo() : self.controller.toggleCurrentWord()
            self.feedback = nil
            if !ok { NSSound.beep() }
        }
    }
    @objc private func performToggle() { act(false) }
    @objc private func performUndo() { act(true) }

    private static func editorSettingsURL(for id: String) -> URL? {
        let scheme: String
        switch id {
        case "com.microsoft.VSCode": scheme = "vscode"
        case "com.todesktop.230313mzl4w4u92": scheme = "cursor"
        default: return nil
        }
        return URL(string: "\(scheme)://settings/editor.accessibilitySupport")
    }

    @objc private func openEditorSettings(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? NSRunningApplication,
              let bundle = app.bundleURL, let id = app.bundleIdentifier,
              let url = Self.editorSettingsURL(for: id) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration())
    }

    private func remember(_ word: String) {
        wordQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.wordList.add(word)
                DispatchQueue.main.async { self.refreshSettings() }
            } catch { DispatchQueue.main.async { self.feedback = "Could not save the word exclusion" } }
        }
    }

    private func editWord(_ edit: SettingsWordEdit) throws {
        switch edit {
        case let .saveExclusion(previous, word):
            try wordQueue.sync { try wordList.save(previous: previous, word: word) }
        case let .removeExclusion(word):
            try wordQueue.sync { try wordList.remove(word) }
        case let .saveOverride(previous, rule):
            guard selected.contains(rule.layoutID) else { throw WordListError.unavailableLayout }
            try overrides.save(previous: previous, rule: rule)
        case let .removeOverride(word):
            overrides.remove(word)
        }
    }

    private func preferencesChanged() {
        monitor.contextChanged()
        feedback = nil
        sync(resetContext: true)
        refreshSettings()
    }

    private func refreshSettings() {
        if settingsWindow?.isVisible == true { settingsModel.refresh() }
    }

    @MainActor @objc private func checkForUpdates() { AppUpdater.shared.check() }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: SimbaSettingsView.defaultSize),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = L10n.text("Simba Switcher Settings")
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SimbaSettingsView(model: settingsModel))
            window.contentMinSize = NSSize(width: 640, height: 440)
            window.center()
            window.setFrameAutosaveName("SimbaSettingsWindow")
            window.delegate = self
            settingsWindow = window
            installApplicationMenu()
        }
        guard let window = settingsWindow else { return }
        wordQueue.sync { wordList.reload() }
        settingsModel.refresh()
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshSettings() }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        settingsWindow = nil
        if !preferences.choosingFirstLayouts { offerInitialAccessSetup() }
        guard !AppUpdater.shared.showingUpdate else { return }
        let restore = NSApp.isActive ? lastExternalApp : nil
        NSApp.setActivationPolicy(.accessory)
        if let restore, !restore.isTerminated { restore.activate(options: []) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Standard editing commands work in the Settings text fields and lists.
    private func installApplicationMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Simba Switcher")
        appMenu.addItem(withTitle: L10n.text("Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: L10n.text("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.text("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: L10n.text("Quit Simba Switcher"), action: #selector(quit), keyEquivalent: "q").target = self
        appItem.submenu = appMenu
        bar.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: L10n.text("Edit"))
        for (title, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                     ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: L10n.text(title), action: Selector(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        bar.addItem(editItem)
        NSApp.mainMenu = bar
    }

    @objc private func installSublime() {
        guard let plugin = Bundle.main.url(forResource: "OTCSwitcher", withExtension: "py") else {
            feedback = "Sublime Text integration missing from this build"
            return
        }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: false)
            let dir = support.appendingPathComponent("Sublime Text/Packages/OTCSwitcher", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dir.appendingPathComponent(plugin.lastPathComponent)
            let data = try Data(contentsOf: plugin)
            if (try? Data(contentsOf: target)) != data { try data.write(to: target, options: .atomic) }
            feedback = "Sublime Text support installed"
        } catch {
            feedback = "Could not install Sublime Text support"
        }
    }
    @objc private func reconnect() { sync() }
    @objc private func retryAccess() {
        guard let app = focusedApp, let target = missingTarget else { return }
        DispatchQueue.main.async { [weak self] in
            self?.offerAccess(to: app, target: target, automatic: false)
        }
    }

    private func scheduleAccessOffer(for app: NSRunningApplication, target: AccessTarget) {
        guard pendingOffer == nil, accessOffers.shouldOffer(target.id, access: access) else { return }
        // Let rapid app switches settle. Do not mark an app as prompted if
        // it was only briefly active or is already authorized by this point.
        let offer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingOffer = nil
            self.offerAccess(to: app, target: target, automatic: true)
        }
        pendingOffer = offer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: offer)
    }

    private func offerAccess(to app: NSRunningApplication, target: AccessTarget, automatic: Bool) {
        guard !menuTracking, NSApp.modalWindow == nil, !IsSecureEventInputEnabled(),
              !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              access == .limited, missingTarget?.id == target.id,
              !EditorGrant.hasTargetAccess(target.id),
              !automatic || accessOffers.begin(target.id, access: access) else { return }
        let alert = NSAlert()
        alert.messageText = L10n.format("Enable word replacement in %@?", target.name)
        var steps = [SwitcherAccess.selectedApps]
        if let url = target.helperURL {
            steps.append(L10n.text("Teams also needs its WebView. In the Add dialog, press ⇧⌘G and paste this path."))
            let path = NSTextField(wrappingLabelWithString: url.path)
            path.isSelectable = true
            path.preferredMaxLayoutWidth = 340
            path.frame.size = NSSize(width: 340, height: path.intrinsicContentSize.height)
            alert.accessoryView = path
        }
        steps.append(L10n.text("Temporary access works only for apps already listed as Ask First."))
        steps.append(SwitcherAccess.allApps)
        steps.append(SwitcherAccess.privacy)
        alert.informativeText = steps.joined(separator: "\n\n")
        alert.addButton(withTitle: SwitcherAccess.controlTitle)
        alert.addButton(withTitle: L10n.text("Don’t Ask Again")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.text("Request Temporary Access…"))
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            SwitcherAccess.Pane.control.open()
            return
        }
        if response == .alertSecondButtonReturn { accessOffers.dismiss(target.id) }
        guard !app.isTerminated else { return }
        if NSApp.isActive { app.activate(options: []) }
        if response == .alertThirdButtonReturn && preferences.mode != .disabled {
            EditorGrant.requestAccess(to: target.id)
        }
    }

    @objc private func showAccessSetup() {
        guard access.needsSetup, NSApp.modalWindow == nil else { return }
        defaults.set(true, forKey: "shownAccessSetup")
        let stage = access
        let alert = NSAlert()
        alert.messageText = stage.title
        alert.informativeText = stage.instructions
        alert.addButton(withTitle: stage.shouldGuideToInput
            ? L10n.text("Open Input Monitoring Settings…") : SwitcherAccess.controlTitle)
        alert.addButton(withTitle: L10n.text("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if stage.shouldGuideToInput { inputSettings() } else { accessibilitySettings() }
        default: break
        }
    }

    @objc private func accessibilitySettings() {
        guidingSetup = access == .editor
        SwitcherAccess.Pane.control.open()
    }
    @objc private func inputSettings() {
        guidingSetup = false
        SwitcherAccess.Pane.input.open()
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
