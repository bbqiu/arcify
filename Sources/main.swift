import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

// MARK: - Global hotkeys (Carbon). Registered only while Chrome is frontmost.

private var hotKeyCallback: ((UInt32) -> Void)?

final class HotKeys {
    enum ID: UInt32 { case forward = 1, backward, escape, ctrlEscape, copyURL }
    private var base: [EventHotKeyRef] = []
    private var transient: [EventHotKeyRef] = []
    private let signature = OSType(0x5442_5357) // "TBSW"

    init(handler: @escaping (ID) -> Void) {
        hotKeyCallback = { raw in if let id = ID(rawValue: raw) { handler(id) } }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            hotKeyCallback?(hk.id)
            return noErr
        }, 1, &spec, nil, nil)
    }

    var baseActive: Bool { !base.isEmpty }

    /// Registers the configured shortcuts (only while Chrome is frontmost).
    func setBase(_ on: Bool) {
        if on, base.isEmpty {
            let st = SettingsStore.shared.settings
            var refs: [EventHotKeyRef?] = []
            if st.switcherEnabled {
                let k = st.switcherShortcut
                refs.append(register(.forward, k.keyCode, k.mods))
                if k.mods & Shortcut.shift == 0 { refs.append(register(.backward, k.keyCode, k.mods | Shortcut.shift)) }
            }
            if st.copyEnabled { refs.append(register(.copyURL, st.copyShortcut.keyCode, st.copyShortcut.mods)) }
            base = refs.compactMap { $0 }
        } else if !on {
            base.forEach { UnregisterEventHotKey($0) }; base = []
        }
    }

    /// Re-registers after settings change.
    func reloadBase() {
        guard !base.isEmpty else { return }
        setBase(false); setBase(true)
    }

    func setTransient(_ on: Bool) {
        if on, transient.isEmpty {
            let mods = SettingsStore.shared.settings.switcherShortcut.mods
            transient = [register(.escape, kVK_Escape, 0), register(.ctrlEscape, kVK_Escape, mods)].compactMap { $0 }
        } else if !on {
            transient.forEach { UnregisterEventHotKey($0) }; transient = []
        }
    }

    private func register(_ id: ID, _ key: Int, _ mods: Int) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: signature, id: id.rawValue),
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr { Log.write("RegisterEventHotKey \(id) failed: \(status)") }
        return ref
    }
}

// MARK: - Switcher controller

final class Switcher {
    private let chrome = Chrome()          // used on `queue`
    private let quickChrome = Chrome()     // used on the main thread for the fast new-tab check
    private let routeChrome = Chrome()     // used on `routeQueue`
    private let routeQueue = DispatchQueue(label: "arcify.route", qos: .userInteractive)
    private let mru = MRU()
    private let favicons = Favicons()
    private let model = SwitcherModel()
    private lazy var panel = SwitcherPanel(model: model)
    private lazy var hotKeys = HotKeys { [weak self] id in self?.hotKey(id) }

    /// All Chrome scripting runs here so the main thread (keys + panel) never waits on Chrome.
    private let queue = DispatchQueue(label: "arcify.chrome")
    private var snapshot: [ChromeWindow] = []      // main thread only
    private var profileOf: [Int: String] = [:]      // window id -> profile folder, main thread only
    private let profileMap = ProfileMap()           // used on `queue` only
    private var refreshing = false
    private var snapshotAt = Date.distantPast
    private var highestSeenTab: Int?                // Chrome tab ids only grow; nil until the first snapshot
    private var pendingNew: [Int: Date] = [:]       // brand-new tabs not yet checked for duplicates
    private let toast = ToastPanel()

    private var active = false
    private var releaseTimer: Timer?
    private var pollTimer: Timer?
    private var beganAt = Date()

    func start() {
        model.icon = { [weak self] in self?.favicons.image(for: $0) }
        model.onPick = { [weak self] i in self?.model.selection = i; self?.commit() }
        favicons.reload()
        _ = panel   // build the panel up front so the first show is instant

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.frontmostChanged() }
        frontmostChanged()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func frontmostChanged() {
        let chromeFront = chrome.isFrontmost
        if !chromeFront, active { end() }
        hotKeys.setBase(chromeFront)
        if chromeFront { refresh() }
    }

    /// Re-reads Chrome's windows/tabs in the background and records the active tab.
    private func refresh() {
        guard !refreshing, chrome.isFrontmost else { return }
        refreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            let t0 = Date()
            let windows = self.chrome.windows().filter { w in
                // Skip extension popup windows (QuicKey keeps one around).
                !(w.tabs.count == 1 && w.tabs[0].url.hasPrefix("chrome-extension://"))
            }
            let ms = Date().timeIntervalSince(t0) * 1000
            let profiles = self.profileMap.profiles(for: windows.map(\.id))
            DispatchQueue.main.async {
                self.refreshing = false
                if ms > 400 { Log.write(String(format: "slow tab read: %.0f ms", ms)) }
                self.apply(windows, profiles: profiles)
            }
        }
    }

    private func apply(_ windows: [ChromeWindow], profiles: [Int: String]) {
        guard !windows.isEmpty else { return }
        if !active {
            snapshot = windows
            snapshotAt = Date()
            profileOf.merge(profiles) { _, new in new }
            mru.touch(windows[0].activeTabID)
        }
        checkDuplicates(windows, profiles: profiles)
    }

    /// If a tab opened since the last read (e.g. a ⌘-click), read Chrome again right now
    /// so the switcher includes it. The check itself takes a few milliseconds.
    private func catchUpWithNewTabs() {
        guard let high = highestSeenTab, let newest = quickChrome.highestTabID(), newest > high else { return }
        let t0 = Date()
        let windows = quickChrome.windows().filter { w in
            !(w.tabs.count == 1 && w.tabs[0].url.hasPrefix("chrome-extension://"))
        }
        apply(windows, profiles: [:])
        Log.write(String(format: "caught up with new tab %d in %.0f ms", newest, Date().timeIntervalSince(t0) * 1000))
    }

    private func hotKey(_ id: HotKeys.ID) {
        switch id {
        case .forward: step(+1)
        case .backward: step(-1)
        case .escape, .ctrlEscape: end()
        case .copyURL: copyURL()
        }
    }

    private func step(_ delta: Int) {
        if active {
            model.selection = wrapIndex(model.selection + delta, count: model.tabs.count)
            showPanel()
            return
        }
        begin(delta)
    }

    private func begin(_ delta: Int) {
        catchUpWithNewTabs()
        guard let front = snapshot.first else { refresh(); return }
        // Only the front window's profile; if it can't be placed yet, show everything.
        var scoped = snapshot
        if !SettingsStore.shared.settings.switcherAllProfiles, let mine = profileOf[front.id] {
            scoped = snapshot.filter { profileOf[$0.id] == mine }
        }
        let tabs = orderTabs(scoped.flatMap(\.tabs), mru: mru.order, currentID: front.activeTabID)
        guard tabs.count > 1 else { return }
        Log.write("begin: first tabs \(tabs.prefix(3).map(\.id)), snapshot age \(Int(Date().timeIntervalSince(snapshotAt) * 1000)) ms")

        active = true
        beganAt = Date()
        model.tabs = tabs
        model.selection = wrapIndex(delta > 0 ? 1 : -1, count: tabs.count)
        hotKeys.setTransient(true)
        panel.place(rows: tabs.count, near: front.bounds)

        // A quick tap flips to the last tab without flashing the panel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.showPanel() }
        releaseTimer = Timer(timeInterval: 0.008, repeats: true) { [weak self] _ in
            if !Switcher.holdKeysDown() { self?.commit() }
        }
        RunLoop.main.add(releaseTimer!, forMode: .common)
    }

    private func showPanel() {
        guard active, !panel.isVisible else { return }
        panel.orderFrontRegardless()
    }

    /// True while the switcher shortcut's modifiers (other than Shift) are all held.
    /// Checks two sources because Karabiner posts through a virtual keyboard.
    static func holdKeysDown() -> Bool {
        let mods = SettingsStore.shared.settings.switcherShortcut.mods
        var need: CGEventFlags = []
        if mods & Shortcut.control != 0 { need.insert(.maskControl) }
        if mods & Shortcut.option != 0 { need.insert(.maskAlternate) }
        if mods & Shortcut.cmd != 0 { need.insert(.maskCommand) }
        if need.isEmpty { need = .maskControl }
        let a = CGEventSource.flagsState(.combinedSessionState), b = CGEventSource.flagsState(.hidSystemState)
        return a.isSuperset(of: need) || b.isSuperset(of: need)
    }

    func settingsChanged() { hotKeys.reloadBase() }

    private func commit() {
        guard active else { return }
        let tab = model.tabs.indices.contains(model.selection) ? model.tabs[model.selection] : nil
        let held = Date().timeIntervalSince(beganAt) * 1000
        end()
        guard let tab else { return }
        mru.touch(tab.id)
        // Switch after the panel is gone; Chrome scripting happens off the main thread.
        queue.async { [weak self] in
            guard let self else { return }
            let t0 = Date()
            self.chrome.activate(tab)
            let now = self.chrome.activeTab()
            Log.write(String(format: "switch: held %.0f ms, activate %.0f ms, wanted %d, now active %@",
                             held, Date().timeIntervalSince(t0) * 1000, tab.id, now.map { "\($0.tab) in window \($0.window)" } ?? "unknown"))
            DispatchQueue.main.async { self.refresh() }
        }
    }

    private func end() {
        active = false
        releaseTimer?.invalidate(); releaseTimer = nil
        hotKeys.setTransient(false)
        panel.orderOut(nil)
    }

    func reloadIcons() { favicons.reload() }

    // MARK: Duplicate tabs

    /// A tab that appears after startup and lands on a URL already open in an older tab
    /// of the same profile is closed, and the older tab is shown instead. Established tabs
    /// are never touched: each new tab is checked once, the first time it has a web URL.
    private func checkDuplicates(_ windows: [ChromeWindow], profiles: [Int: String]) {
        let all = windows.flatMap(\.tabs)
        let ids = Set(all.map(\.id))
        // Only ids above anything seen before are new. A tab that briefly drops out of a
        // read (e.g. while Chrome opens a window) and comes back is never treated as new.
        if let high = highestSeenTab {
            let fresh = ids.filter { $0 > high }.sorted()
            for id in fresh { pendingNew[id] = Date() }
            // A newly opened tab is the next Control-Tab target (newest first), right after
            // the tab you're on.
            if !fresh.isEmpty, !active {
                fresh.forEach(mru.touch)
                if let current = windows.first?.activeTabID { mru.touch(current) }
                Log.write("new tabs \(fresh); recent order now \(Array(mru.order.prefix(4)))")
            }
        }
        highestSeenTab = max(highestSeenTab ?? 0, ids.max() ?? 0)
        pendingNew = pendingNew.filter { ids.contains($0.key) && Date().timeIntervalSince($0.value) < 15 }

        for tab in all where pendingNew[tab.id] != nil {
            guard webURL(tab.url) != nil else { continue }   // still loading / new tab page
            pendingNew[tab.id] = nil
            let peers: [ChromeTab]
            if let mine = profiles[tab.windowID] {
                peers = windows.filter { profiles[$0.id] == mine }.flatMap(\.tabs)
            } else {
                peers = windows.first { $0.id == tab.windowID }?.tabs ?? []   // profile unknown: same window only
            }
            let windowTabs = windows.first { $0.id == tab.windowID }?.tabs ?? []
            if isExplicitDuplicate(tab, windowTabs: windowTabs) {
                Log.write("duplicate: kept tab \(tab.id), it was duplicated on purpose")
                continue
            }
            guard SettingsStore.shared.settings.dedupeEnabled,
                  let existing = matchingTab(tab, in: peers, mru: mru.order) else { continue }
            queue.async { [weak self] in
                guard let self else { return }
                // Recheck right before acting: never close a tab that has moved on.
                guard self.chrome.url(of: tab) == tab.url else { return }
                self.chrome.activate(existing)
                guard self.chrome.url(of: tab) == tab.url else { return }
                self.chrome.close(tab)
                Log.write("duplicate: closed new tab \(tab.id), showed \(existing.id) (\(URL(string: tab.url)?.host ?? "?"))")
                DispatchQueue.main.async { self.mru.touch(existing.id); self.refresh() }
            }
        }
    }

    // MARK: Copy URL (Command-Shift-C in Chrome)

    private func copyURL() {
        queue.async { [weak self] in
            guard let self, let url = self.chrome.frontURL(), !url.isEmpty else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
                if SettingsStore.shared.settings.copyToast {
                    self.toast.show("Copied URL", detail: URL(string: url)?.host ?? url)
                }
            }
        }
    }

    // MARK: Link routing

    /// Opens a link from another app in the right Chrome profile, reusing an open tab
    /// with exactly the same URL in that profile if there is one.
    func open(_ url: URL) {
        let t0 = Date()
        let profile = SettingsStore.shared.settings.route(url).profile
        // Decide from the tab list we already have (no fresh Chrome read on the way).
        let windows = snapshot.filter { profileOf[$0.id] == profile }
        let existing = webURL(url.absoluteString) == nil ? nil
            : windows.flatMap(\.tabs).first { $0.url == url.absoluteString }
        let targetWindow = windows.first?.id
        // Links get their own queue so they never wait behind background tab polling.
        routeQueue.async { [weak self] in
            guard let self else { return }
            var how = "new window"
            if self.routeChrome.pid != nil, let hit = existing, self.routeChrome.activate(hit) {
                how = "existing tab"
            } else if self.routeChrome.pid != nil, let w = targetWindow, self.routeChrome.newTab(url, inWindow: w) {
                how = "new tab"
            } else {
                self.routeChrome.open(url, profile: profile)
            }
            Log.write(String(format: "route %@ -> %@ (%@) in %.0f ms", url.host ?? "?", profile, how,
                             Date().timeIntervalSince(t0) * 1000))
            DispatchQueue.main.async { self.refresh() }
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let switcher = Switcher()
    private var statusItem: NSStatusItem?
    private var queues: GitHub.Queues?
    private var prError: GitHub.Failure?
    private var prUpdated: Date?
    private var prLoading = false
    private var prTimer: Timer?
    private let settingsWindow = SettingsWindowController()
    private var prsWereShown = SettingsStore.shared.settings.showPRs

    func applicationDidFinishLaunching(_ note: Notification) {
        switcher.start()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Arcify")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        item.isVisible = SettingsStore.shared.settings.showInMenuBar
        refreshPRs()
        schedulePRTimer()
        SettingsStore.shared.onChange = { [weak self] in self?.settingsChanged() }
        // First launch on this Mac: show Settings so the user can pick features and rules.
        if SettingsStore.shared.isFirstRun { DispatchQueue.main.async { self.settingsWindow.show() } }
        Log.write("started")
    }

    /// Links from other apps (Arcify is registered as an http/https handler).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { switcher.open(url) }
    }

    // MARK: PRs

    private var showPRs: Bool { SettingsStore.shared.settings.showPRs }

    private var lastPRConfig = ""

    private func settingsChanged() {
        let st = SettingsStore.shared.settings
        switcher.settingsChanged()
        statusItem?.isVisible = st.showInMenuBar
        let config = "\(st.prRefreshMinutes)|\(st.prOrganization)"
        if config != lastPRConfig { lastPRConfig = config; schedulePRTimer() }
        updateCount()
        guard showPRs != prsWereShown else { return }
        prsWereShown = showPRs
        if showPRs { refreshPRs() } else { queues = nil; prError = nil; prUpdated = nil; updateCount() }
    }

    private func schedulePRTimer() {
        let st = SettingsStore.shared.settings
        lastPRConfig = "\(st.prRefreshMinutes)|\(st.prOrganization)"
        prTimer?.invalidate()
        prTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(1, st.prRefreshMinutes) * 60), repeats: true) { [weak self] _ in
            self?.refreshPRs()
        }
    }

    private func updateCount() {
        let reviews = queues?.reviews.count ?? 0
        let show = showPRs && SettingsStore.shared.settings.prShowCount && reviews > 0
        statusItem?.button?.title = show ? " \(reviews)" : ""
    }

    /// Opening Arcify again (Finder, Spotlight) shows Settings, useful when the icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    private func refreshPRs() {
        guard showPRs, !prLoading else { return }
        prLoading = true
        DispatchQueue.global(qos: .utility).async {
            let result = GitHub.fetch(organization: SettingsStore.shared.settings.prOrganization)
            DispatchQueue.main.async {
                self.prLoading = false
                guard self.showPRs else { return }
                switch result {
                case .success(let q): self.queues = q; self.prError = nil; self.prUpdated = Date()
                case .failure(let f): self.prError = f
                }
                self.updateCount()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func header(_ t: String) { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }

        if !showPRs {
            // PR list turned off in Settings.
        } else if let q = queues {
            addSection(menu, "My PRs", q.mine)
            menu.addItem(.separator())
            addSection(menu, "Needs review", q.reviews)
        } else if prError == nil {
            header("Loading pull requests…")
        }
        if let e = prError {
            let i = NSMenuItem(title: "⚠︎ " + e.description, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        if showPRs {
            let r = NSMenuItem(title: "Refresh PRs", action: #selector(refreshNow), keyEquivalent: "r")
            r.target = self
            menu.addItem(r)
            if let u = prUpdated {
                let f = RelativeDateTimeFormatter(); f.unitsStyle = .short
                header("Updated " + f.localizedString(for: u, relativeTo: Date()))
            }
            menu.addItem(.separator())
        }
        if NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)?.lastPathComponent != "Arcify.app" {
            let def = NSMenuItem(title: "Make Arcify the Default Browser…", action: #selector(makeDefault), keyEquivalent: "")
            def.target = self
            menu.addItem(def)
        }
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let reload = NSMenuItem(title: "Reload Icons", action: #selector(reloadIcons), keyEquivalent: "")
        reload.target = self
        menu.addItem(reload)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Arcify", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func addSection(_ menu: NSMenu, _ title: String, _ prs: [PullRequest]) {
        let h = NSMenuItem(title: "\(title) (\(prs.count))", action: nil, keyEquivalent: "")
        h.isEnabled = false
        menu.addItem(h)
        if prs.isEmpty {
            let i = NSMenuItem(title: "None", action: nil, keyEquivalent: ""); i.isEnabled = false; i.indentationLevel = 1
            menu.addItem(i)
        }
        for pr in prs.prefix(30) {
            let shortRepo = pr.repo.split(separator: "/").last.map(String.init) ?? pr.repo
            var title = "\(shortRepo)#\(pr.number)  \(pr.title)"
            if title.count > 70 { title = String(title.prefix(69)) + "…" }
            let i = NSMenuItem(title: (pr.isDraft ? "◌ " : "") + title, action: #selector(openPR(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = pr.url
            i.toolTip = "\(pr.repo)#\(pr.number): \(pr.title)"
            i.indentationLevel = 1
            menu.addItem(i)
        }
    }

    @objc private func openPR(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String, let url = URL(string: s) { switcher.open(url) }
    }

    @objc private func refreshNow() { refreshPRs() }

    @objc private func openSettings() { settingsWindow.show() }

    /// macOS asks the user to confirm the change.
    @objc private func makeDefault() {
        let me = Bundle.main.bundleURL
        for scheme in ["http", "https"] {
            NSWorkspace.shared.setDefaultApplication(at: me, toOpenURLsWithScheme: scheme) { err in
                if let err { Log.write("set default \(scheme) failed: \(err)") }
            }
        }
    }

    @objc private func toggleLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { Log.write("login item error: \(error)") }
    }

    @objc private func reloadIcons() { switcher.reloadIcons() }
}

// MARK: - Entry point

if CommandLine.arguments.contains("--selftest") {
    let a = SelfTest.run(), b = SelfTest2.run(), c = SelfTest3.run()
    exit(a && b && c ? 0 : 1)
}

// Renders the Settings window to a PNG for design review: Arcify --snapshot out.png [dark|light]
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
    _ = NSApplication.shared
    let dark = CommandLine.arguments.count > i + 2 && CommandLine.arguments[i + 2] == "dark"
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
    w.styleMask = [.titled, .closable, .fullSizeContentView]
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    w.setContentSize(NSSize(width: 820, height: 640))
    w.center()
    w.alphaValue = 1
    w.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(2.0))
    // Our own window can be captured without Screen Recording permission.
    if let img = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.boundsIgnoreFraming, .bestResolution]) {
        let rep = NSBitmapImageRep(cgImage: img)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
