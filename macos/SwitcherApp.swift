import AppKit
import ApplicationServices
import Carbon
import SwiftUI

final class SwitcherApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let defaults = UserDefaults.standard
    private let preferences = SwitchingPreferences(defaults: .standard)
    private let layouts = NativeLayouts()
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

    private var currentEditor: Bool {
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
            defaults.set(ids.sorted(), forKey: "selectedLayouts")
        }
        return ids
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        permissionTimer = .scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            self?.sync()
        }
        permissionTimer?.tolerance = 1
        AppUpdater.shared.start { [weak self] in self?.settingsWindow != nil }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let owner = FocusedEditor.keyboardApplication() else { return }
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
        let accessibility = mode != .disabled && AXIsProcessTrusted()
        let frontmost = accessibility ? FocusedEditor.keyboardApplication() : workspaceApp
        let focusChanged = focusedApp?.processIdentifier != frontmost?.processIdentifier
        focusedApp = frontmost
        monitor.focusChanged(to: workspaceApp?.processIdentifier)
        let external = frontmost.flatMap { $0.processIdentifier != getpid() && $0.bundleIdentifier != nil ? $0 : nil }
        if let external { lastExternalApp = external }
        let displayedApp = external?.bundleIdentifier ?? lastExternalApp?.bundleIdentifier
        if mode == .disabled {
            mascot.setRestingPose(.disabled)
        } else if mode == .automatic, let displayedApp, !preferences.allowsAutomatic(in: displayedApp) {
            mascot.setRestingPose(.filtered)
        } else {
            mascot.setRestingPose(.awake)
        }
        if focusChanged && external != nil && mode != .disabled {
            layouts.refreshOrder()
            wordQueue.async { [wordList] in wordList.reload() }
        }
        let ids = mode == .disabled ? [] : selected
        monitor.configure(hotkey: .current, manualEnabled: ids.count >= 2 && external != nil)
        if accessibility {
            if !monitor.isRunning { _ = monitor.start() }
        } else if monitor.hasTap { monitor.stop() }
        controller.skipAfterLeftArrow = defaults.object(forKey: "skipAfterLeftArrow") as? Bool ?? true
        let policy = preferences.policy(for: external?.bundleIdentifier, selected: ids)
        if !focusChanged && policy != activePolicy { monitor.contextChanged() }
        activePolicy = policy
        let enabled = accessibility && monitor.isRunning && policy.manual
        controller.configure(selected: ids, automatic: policy.automatic, enabled: enabled,
                             focusChanged: focusChanged || resetContext)
        if focusChanged, let target = policy.focusLayout, accessibility, currentEditor,
           !IsSecureEventInputEnabled(), layouts.current()?.id != target { _ = layouts.select(target) }
        let state: String
        if mode == .disabled { state = L10n.text("Disabled") }
        else if !accessibility { state = L10n.text("Allow Accessibility") }
        else if !monitor.isRunning { state = L10n.text("Reconnect keyboard monitor") }
        else if ids.count < 2 { state = L10n.text("Choose layouts") }
        else if mode == .automatic && !policy.automatic && external != nil { state = L10n.text("Manual in this app") }
        else { state = mode.title }
        item.button?.title = mode != .disabled && (!accessibility || !monitor.isRunning) ? "!" : ""
        item.button?.toolTip = L10n.format("Simba Switcher · %@", state)
        item.button?.setAccessibilityLabel(L10n.format("Simba Switcher, %@", state))
    }

    func menuWillOpen(_ menu: NSMenu) { menuTracking = true }
    func menuDidClose(_ menu: NSMenu) { menuTracking = false }
    func menuNeedsUpdate(_ menu: NSMenu) {
        sync()
        menu.removeAllItems()
        let mode = preferences.mode
        if mode != .disabled && !AXIsProcessTrusted() {
            add(L10n.text("Allow Accessibility…"), #selector(accessibility), to: menu)
            let help = submenu(L10n.text("Accessibility setup help"), in: menu)
            add(L10n.text("If the previous version is already enabled,"), nil, to: help)
            add(L10n.text("remove its entry with −, then choose Allow Accessibility… again."), nil, to: help)
            help.addItem(.separator())
            add(L10n.text("Open Accessibility Settings…"), #selector(accessibilitySettings), to: help)
        }
        if mode != .disabled && AXIsProcessTrusted() && !monitor.isRunning {
            add(L10n.text("Reconnect keyboard monitor"), #selector(reconnect), to: menu)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if let feedback {
            add(L10n.text(feedback), nil, to: menu)
        }
        if mode != .disabled {
            add(controller.manualStatus.map { L10n.format("Last action · %@", L10n.text($0)) }
                ?? L10n.format("Waiting for %@", Hotkey.current.title), nil, to: menu)
        }
        let selectedIDs = selected
        let enabled = monitor.isRunning && activePolicy.manual && currentEditor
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
        defaults.set(ids.sorted(), forKey: "selectedLayouts")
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
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 672, height: 568),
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
    private func settings(_ url: String) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
    @objc private func accessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    @objc private func accessibilitySettings() {
        settings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
