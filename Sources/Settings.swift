import Foundation

struct RoutingRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var pattern: String
    var profile: String     // Chrome profile folder, e.g. "Profile 2"
}

/// A keyboard shortcut: macOS virtual key code + Carbon modifier mask.
struct Shortcut: Codable, Equatable {
    var keyCode: Int
    var mods: Int          // Carbon: cmd 256, shift 512, option 2048, control 4096

    static let cmd = 256, shift = 512, option = 2048, control = 4096

    var symbols: [String] {
        var out: [String] = []
        if mods & Shortcut.control != 0 { out.append("⌃") }
        if mods & Shortcut.option != 0 { out.append("⌥") }
        if mods & Shortcut.shift != 0 { out.append("⇧") }
        if mods & Shortcut.cmd != 0 { out.append("⌘") }
        out.append(Shortcut.keyName(keyCode))
        return out
    }

    static func keyName(_ code: Int) -> String {
        let special: [Int: String] = [48: "Tab", 49: "Space", 36: "Return", 51: "Delete", 53: "Esc", 50: "`",
                                      123: "←", 124: "→", 125: "↓", 126: "↑", 27: "-", 24: "=", 33: "[", 30: "]",
                                      41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 42: "\\"]
        if let s = special[code] { return s }
        let letters: [Int: String] = [0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J",
                                      40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S",
                                      17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
                                      29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9"]
        return letters[code] ?? "Key \(code)"
    }
}

struct ArcifySettings: Codable, Equatable {
    var switcherShortcut = Shortcut(keyCode: 48, mods: Shortcut.control)
    var copyShortcut = Shortcut(keyCode: 8, mods: Shortcut.cmd | Shortcut.shift)
    // General
    var showInMenuBar = true
    // Tab switcher
    var switcherEnabled = true
    var switcherAllProfiles = false
    // Duplicate tabs
    var dedupeEnabled = true
    // Link routing
    var routingEnabled = true
    var defaultProfile = "Default"     // Chrome's first profile folder
    var rules: [RoutingRule] = []
    // Copy URL
    var copyEnabled = true
    var copyToast = true
    // Pull requests
    var showPRs = true
    var prRefreshMinutes = 2
    var prOrganization = ""
    var prShowCount = true

    init() {}

    /// Missing keys (older settings files) fall back to the defaults above.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ArcifySettings()
        func v<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? fallback }
        showInMenuBar = v(.showInMenuBar, d.showInMenuBar)
        switcherShortcut = v(.switcherShortcut, d.switcherShortcut)
        copyShortcut = v(.copyShortcut, d.copyShortcut)
        switcherEnabled = v(.switcherEnabled, d.switcherEnabled)
        switcherAllProfiles = v(.switcherAllProfiles, d.switcherAllProfiles)
        dedupeEnabled = v(.dedupeEnabled, d.dedupeEnabled)
        routingEnabled = v(.routingEnabled, d.routingEnabled)
        defaultProfile = v(.defaultProfile, d.defaultProfile)
        rules = v(.rules, d.rules)
        copyEnabled = v(.copyEnabled, d.copyEnabled)
        copyToast = v(.copyToast, d.copyToast)
        showPRs = v(.showPRs, d.showPRs)
        prRefreshMinutes = v(.prRefreshMinutes, d.prRefreshMinutes)
        prOrganization = v(.prOrganization, d.prOrganization)
        prShowCount = v(.prShowCount, d.prShowCount)
    }

    /// All features on, sample rules: what the screenshots show.
    static func demo(_ base: ArcifySettings) -> ArcifySettings {
        var d = ArcifySettings()
        d.rules = base.rules
        d.defaultProfile = base.defaultProfile
        return d
    }

    /// Sample rules used by the self-tests and the demo screenshots (not installed by default).
    static let exampleRules: [RoutingRule] = [
        ("github.com/acme-*", "Profile 1"), ("acme.atlassian.net", "Profile 1"), ("acme.okta.com", "Profile 1"),
        ("github.com/my-name", "Profile 2"), ("github.com/oss-project/oss-project", "Profile 2"),
        ("news.ycombinator.com", "Profile 2"),
    ].map { RoutingRule(pattern: $0.0, profile: $0.1) }

    /// Profile folder for a link: the first matching rule, else the default.
    func route(_ url: URL) -> (profile: String, rule: RoutingRule?) {
        if routingEnabled, let r = rules.first(where: { ruleMatches($0.pattern, url) }) { return (r.profile, r) }
        return (defaultProfile, nil)
    }
}

/// Settings saved as JSON in ~/Library/Application Support/Arcify/settings.json.
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published var settings: ArcifySettings { didSet { if settings != oldValue { save(); onChange?() } } }
    var onChange: (() -> Void)?

    private let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Arcify/settings.json")

    /// True the first time Arcify runs on this Mac (no settings file yet).
    let isFirstRun: Bool

    private init() {
        isFirstRun = !FileManager.default.fileExists(atPath: url.path)
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(ArcifySettings.self, from: data) {
            settings = s
        } else {
            settings = ArcifySettings()
        }
        if ProcessInfo.processInfo.environment["ARCIFY_DEMO"] != nil {
            // Screenshot mode: sample data, never saved.
            settings.rules = ArcifySettings.exampleRules
            settings.defaultProfile = "Profile 1"
            settings = ArcifySettings.demo(settings)
            return
        }
        if isFirstRun {
            // Default to the first Chrome profile that exists on this Mac.
            let folders = ChromeProfileInfo.all().map(\.id)
            if !folders.contains(settings.defaultProfile), let first = folders.first { settings.defaultProfile = first }
            save()
        }
    }

    private func save() {
        if ProcessInfo.processInfo.environment["ARCIFY_DEMO"] != nil { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(settings) { try? data.write(to: url, options: .atomic) }
    }
}

/// Chrome profiles from Chrome's "Local State": folder + display name.
struct ChromeProfileInfo: Identifiable, Hashable {
    let id: String      // folder
    let name: String
    var email: String = ""
    var colorSeed: UInt32? = nil   // Chrome's profile theme seed (ARGB)

    static func all() -> [ChromeProfileInfo] {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = (json["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] else { return [] }
        return info.map { k, v in
            ChromeProfileInfo(id: k, name: (v["name"] as? String) ?? k, email: (v["user_name"] as? String) ?? "",
                              colorSeed: (v["profile_color_seed"] as? Int).map { UInt32(truncatingIfNeeded: $0) })
        }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}
