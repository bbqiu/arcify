import AppKit
import SwiftUI
import ServiceManagement

// MARK: - Profile styling

extension ChromeProfileInfo {
    /// A clear, saturated version of the profile's Chrome theme color.
    var color: Color {
        guard let seed = colorSeed else {
            let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green]
            return palette[abs(id.hashValue) % palette.count]
        }
        let ns = NSColor(srgbRed: CGFloat((seed >> 16) & 0xFF) / 255, green: CGFloat((seed >> 8) & 0xFF) / 255,
                         blue: CGFloat(seed & 0xFF) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.usingColorSpace(.sRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: Double(h), saturation: max(Double(s), 0.55), brightness: 0.88)
    }
}

// MARK: - Panes

enum Pane: String, CaseIterable, Identifiable {
    case general, routing, pullRequests
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .routing: return "Link Routing"
        case .pullRequests: return "Pull Requests"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .routing: return "arrow.triangle.branch"
        case .pullRequests: return "arrow.triangle.pull"
        }
    }
    var tint: Color {
        switch self {
        case .general: return .gray
        case .routing: return .purple
        case .pullRequests: return .green
        }
    }
    /// Extra words the sidebar search matches.
    var keywords: String {
        switch self {
        case .general: return "login startup menu bar default browser shortcuts tab switcher control copy url clipboard duplicate"
        case .routing: return "finicky rules profile links browser"
        case .pullRequests: return "github gh review prs organization refresh"
        }
    }
    static let topGroup: [Pane] = [.general]
    static let featureGroup: [Pane] = [.routing, .pullRequests]
}

struct PaneIcon: View {
    let pane: Pane
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(pane.tint.gradient)
            .frame(width: 22, height: 22)
            .overlay(Image(systemName: pane.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white))
    }
}

// MARK: - Window content

struct SettingsView: View {
    @ObservedObject var store = SettingsStore.shared
    @State private var selection: Pane? = Pane(rawValue: ProcessInfo.processInfo.environment["ARCIFY_SNAPSHOT_PANE"] ?? "") ?? .general
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                section("Arcify", Pane.topGroup)
                section("Features", Pane.featureGroup)
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 210, ideal: 220, max: 260)
        } detail: {
            Group {
                switch selection ?? .general {
                case .general: GeneralPane()
                case .routing: RoutingPane()
                case .pullRequests: PullRequestsPane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle((selection ?? .general).title)
        }
        .frame(minWidth: 780, minHeight: 560)
    }

    @ViewBuilder
    private func section(_ title: String, _ panes: [Pane]) -> some View {
        let shown = panes.filter(matches)
        if !shown.isEmpty {
            Section(title) {
                ForEach(shown) { pane in
                    Label { Text(pane.title) } icon: { PaneIcon(pane: pane) }
                        .tag(pane)
                }
            }
        }
    }

    private func matches(_ pane: Pane) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || pane.title.lowercased().contains(q) || pane.keywords.contains(q)
    }
}

// MARK: - Shared bits

struct KeyCaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { k in
                Text(k)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            }
        }
    }
}

/// A two-line row label: title plus a smaller secondary caption.
struct RowLabel: View {
    let title: String
    var caption: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let caption { Text(caption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

// MARK: - General

struct GeneralPane: View {
    @ObservedObject var store = SettingsStore.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var isDefault = GeneralPane.arcifyIsDefault()

    var body: some View {
        Form {
            Section("Tab Switcher") {
                Toggle(isOn: $store.settings.switcherEnabled) {
                    RowLabel(title: "Enable tab switcher", caption: "Hold the modifier and tap the key to step through recent tabs; release to switch. A quick tap flips to your last tab.")
                }
                Group {
                    LabeledContent("Shortcut") { ShortcutRecorder(shortcut: $store.settings.switcherShortcut, needsModifier: true) }
                    LabeledContent("Go backward") {
                        if store.settings.switcherShortcut.mods & Shortcut.shift == 0 {
                            KeyCaps(keys: Shortcut(keyCode: store.settings.switcherShortcut.keyCode,
                                                   mods: store.settings.switcherShortcut.mods | Shortcut.shift).symbols)
                        } else {
                            Text("Not available with ⇧ in the shortcut").foregroundStyle(.secondary)
                        }
                    }
                    Picker(selection: $store.settings.switcherAllProfiles) {
                        Text("Current profile").tag(false)
                        Text("All profiles").tag(true)
                    } label: {
                        RowLabel(title: "Show tabs from", caption: "Tabs you just opened, like a ⌘-click, come right after the current tab.")
                    }
                }
                .disabled(!store.settings.switcherEnabled)
            }

            Section("Copy URL") {
                Toggle(isOn: $store.settings.copyEnabled) {
                    RowLabel(title: "Enable copy URL shortcut", caption: "Copies the current Chrome tab's address. When off, the key goes back to Chrome.")
                }
                Group {
                    LabeledContent("Shortcut") { ShortcutRecorder(shortcut: $store.settings.copyShortcut, needsModifier: true) }
                    Toggle(isOn: $store.settings.copyToast) {
                        RowLabel(title: "Show confirmation", caption: "A small “Copied URL” message near the bottom of the screen.")
                    }
                }
                .disabled(!store.settings.copyEnabled)
            }

            Section("Duplicate Tabs") {
                Toggle(isOn: $store.settings.dedupeEnabled) {
                    RowLabel(title: "Switch to existing tabs",
                             caption: "When a new tab opens a URL already open in the same profile, Arcify shows the existing tab and closes the new one. The URL must match exactly, including ?query and #fragment. Existing tabs are never closed.")
                }
            }

            Section("App") {
                Toggle(isOn: $launchAtLogin) { RowLabel(title: "Launch at login") }
                    .onChange(of: launchAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { Log.write("login item error: \(error)") }
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                Toggle(isOn: $store.settings.showInMenuBar) {
                    RowLabel(title: "Show in menu bar", caption: "Shortcuts still work when the icon is hidden. Open Arcify from Finder to get back here.")
                }
                HStack {
                    RowLabel(title: isDefault ? "Arcify is your default browser" : "Arcify is not your default browser",
                             caption: isDefault ? "Links from other apps go through Link Routing." : "Link Routing only applies to links opened through Arcify.")
                    Spacer()
                    if isDefault {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
                    } else {
                        Button("Make Default…") {
                            for scheme in ["http", "https"] {
                                NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme) { _ in
                                    DispatchQueue.main.async { isDefault = GeneralPane.arcifyIsDefault() }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { isDefault = GeneralPane.arcifyIsDefault() }
    }

    static func arcifyIsDefault() -> Bool {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)?.lastPathComponent == "Arcify.app"
    }
}

/// Click, then press a key combination. Escape cancels; Delete restores nothing (keeps current).
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    var needsModifier = true
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        HStack(spacing: 8) {
            if let hint { Text(hint).font(.caption).foregroundStyle(.orange) }
            Button(action: toggle) {
                Group {
                    if recording {
                        Text("Type shortcut…").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                    } else {
                        KeyCaps(keys: shortcut.symbols).padding(.horizontal, 4).padding(.vertical, 2)
                    }
                }
                .frame(minWidth: 110)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(recording ? 0.02 : 0.04)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(recording ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: recording ? 1.5 : 1))
            }
            .buttonStyle(.plain)
            .help("Click, then press the new shortcut. Esc cancels.")
        }
        .onDisappear(perform: stop)
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        hint = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }      // Esc cancels
            var mods = 0
            if e.modifierFlags.contains(.command) { mods |= Shortcut.cmd }
            if e.modifierFlags.contains(.shift) { mods |= Shortcut.shift }
            if e.modifierFlags.contains(.option) { mods |= Shortcut.option }
            if e.modifierFlags.contains(.control) { mods |= Shortcut.control }
            if needsModifier && mods & (Shortcut.cmd | Shortcut.option | Shortcut.control) == 0 {
                hint = "Include ⌘, ⌥ or ⌃"
                return nil
            }
            shortcut = Shortcut(keyCode: Int(e.keyCode), mods: mods)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: - Link routing

struct RoutingPane: View {
    @ObservedObject var store = SettingsStore.shared
    @State private var profiles = ChromeProfileInfo.all()
    @State private var testURL = ProcessInfo.processInfo.environment["ARCIFY_SNAPSHOT_URL"] ?? ""

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $store.settings.routingEnabled) {
                    RowLabel(title: "Route links to Chrome profiles", caption: "When off, every link opens in the default profile.")
                }
            }

            Section("Try a link") {
                HStack(spacing: 10) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    TextField("", text: $testURL, prompt: Text("Paste a link to see where it opens"))
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .textFieldStyle(.plain)
                    if let r = testResult {
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                        ProfilePill(profile: profile(r.profile))
                    }
                }
                if let r = testResult {
                    Text(r.rule.map { "Matched “\($0.pattern)”" } ?? "No rule matched, so it opens in the default profile")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach($store.settings.rules) { $rule in
                    RuleRow(rule: $rule, profiles: profiles,
                            onDelete: { store.settings.rules.removeAll { $0.id == rule.id } },
                            onMove: { move(rule, $0) })
                }
                .onMove { store.settings.rules.move(fromOffsets: $0, toOffset: $1) }
                HStack {
                    Button { store.settings.rules.append(RoutingRule(pattern: "", profile: store.settings.defaultProfile)) } label: {
                        Label("Add Rule", systemImage: "plus")
                    }
                    Spacer()
                }
            } header: {
                Text("Rules")
            } footer: {
                Text("The first matching rule wins. A rule is a domain (subdomains included), optionally with path segments, like github.com/bbqiu. Use * inside a segment: github.com/acme-*. Drag rows or right-click to reorder.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .disabled(!store.settings.routingEnabled)

            Section {
                LabeledContent {
                    ProfileMenu(selection: $store.settings.defaultProfile, profiles: profiles)
                } label: {
                    RowLabel(title: "Everything else opens in")
                }
            }
        }
        .onAppear { profiles = ChromeProfileInfo.all() }
    }

    private var testResult: (profile: String, rule: RoutingRule?)? {
        let text = testURL.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let full = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: full), url.host != nil else { return nil }
        return store.settings.route(url)
    }

    private func profile(_ folder: String) -> ChromeProfileInfo {
        profiles.first { $0.id == folder } ?? ChromeProfileInfo(id: folder, name: folder)
    }

    private func move(_ rule: RoutingRule, _ delta: Int) {
        guard let i = store.settings.rules.firstIndex(of: rule), store.settings.rules.indices.contains(i + delta) else { return }
        store.settings.rules.swapAt(i, i + delta)
    }
}

struct RuleRow: View {
    @Binding var rule: RoutingRule
    let profiles: [ChromeProfileInfo]
    let onDelete: () -> Void
    let onMove: (Int) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 18)
            TextField("", text: $rule.pattern, prompt: Text("domain.com/path"))
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
            Spacer(minLength: 8)
            ProfileMenu(selection: $rule.profile, profiles: profiles)
            Button(action: onDelete) {
                Image(systemName: "minus.circle.fill").foregroundStyle(hovering ? Color.red : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.borderless)
            .help("Remove rule")
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Move Up") { onMove(-1) }
            Button("Move Down") { onMove(1) }
            Divider()
            Button("Delete Rule", role: .destructive, action: onDelete)
        }
    }

    private var icon: String {
        let p = rule.pattern.lowercased()
        if p.hasPrefix("github.com") { return "chevron.left.forwardslash.chevron.right" }
        return "globe"
    }
}

// MARK: - Pull requests

struct PullRequestsPane: View {
    @ObservedObject var store = SettingsStore.shared
    @State private var account: String? = nil
    @State private var checking = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $store.settings.showPRs) {
                    RowLabel(title: "Show pull requests in the menu bar", caption: "“My PRs” and “Needs review” in Arcify's menu. Click one to open it.")
                }
            }
            Section("GitHub account") {
                HStack {
                    if checking {
                        RowLabel(title: "Checking…")
                    } else if let account {
                        RowLabel(title: "Signed in as \(account)", caption: "Uses the GitHub CLI's login. Read-only.")
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
                    } else {
                        RowLabel(title: "Not signed in", caption: "In Terminal, run: gh auth login --hostname github.com")
                        Spacer()
                        Button("Check Again") { check() }
                    }
                }
            }
            Section("Options") {
                Picker("Refresh every", selection: $store.settings.prRefreshMinutes) {
                    ForEach([1, 2, 5, 10, 15], id: \.self) { Text("\($0) min").tag($0) }
                }
                LabeledContent {
                    TextField("", text: $store.settings.prOrganization, prompt: Text("All organizations"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.plain)
                        .frame(maxWidth: 220)
                } label: {
                    RowLabel(title: "Only this organization", caption: "Leave empty for every repo you can see.")
                }
                Toggle(isOn: $store.settings.prShowCount) {
                    RowLabel(title: "Show review count next to the icon")
                }
            }
            .disabled(!store.settings.showPRs)
        }
        .onAppear(perform: check)
    }

    private func check() {
        checking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let login = ProcessInfo.processInfo.environment["ARCIFY_DEMO"] != nil ? "octocat" : GitHub.login()
            DispatchQueue.main.async { account = login; checking = false }
        }
    }
}

// MARK: - Pieces

struct ProfilePill: View {
    let profile: ChromeProfileInfo
    var showChevron = false
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(profile.color).frame(width: 8, height: 8)
            Text(profile.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if showChevron {
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(profile.color.opacity(0.16)))
        .overlay(Capsule().strokeBorder(profile.color.opacity(0.35)))
    }
}

struct ProfileMenu: View {
    @Binding var selection: String
    let profiles: [ChromeProfileInfo]

    var body: some View {
        Menu {
            ForEach(profiles) { p in
                Button { selection = p.id } label: {
                    Text(p.email.isEmpty ? p.name : "\(p.name) — \(p.email)")
                }
            }
        } label: {
            ProfilePill(profile: current, showChevron: true).padding(1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current.email.isEmpty ? current.id : "\(current.email) · \(current.id)")
    }

    private var current: ChromeProfileInfo {
        profiles.first { $0.id == selection } ?? ChromeProfileInfo(id: selection, name: selection)
    }
}

// MARK: - Window

final class SettingsWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Arcify"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 820, height: 600))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
