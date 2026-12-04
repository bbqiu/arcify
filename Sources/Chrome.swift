import AppKit

/// Talks to Google Chrome through its AppleScript interface.
/// All calls run on the main thread; each takes a few milliseconds.
final class Chrome {
    static let bundleID = "com.google.Chrome"

    private lazy var listScript = compile("""
    tell application id "com.google.Chrome"
        set out to {}
        repeat with w in windows
            if mode of w is "normal" then
                set end of out to {id of w, id of active tab of w, bounds of w, id of tabs of w, title of tabs of w, URL of tabs of w}
            end if
        end repeat
        return out
    end tell
    """)

    private lazy var activeScript = compile("""
    tell application id "com.google.Chrome"
        repeat with w in windows
            if mode of w is "normal" then return {id of w, id of active tab of w}
        end repeat
        return {}
    end tell
    """)

    var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Chrome.bundleID
    }

    var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Chrome.bundleID).first?.processIdentifier
    }

    /// Normal (non-incognito) windows, front to back.
    func windows() -> [ChromeWindow] {
        guard let script = listScript, let result = run(script) else { return [] }
        var out: [ChromeWindow] = []
        for i in stride(from: 1, through: result.numberOfItems, by: 1) {
            guard let w = result.atIndex(i), w.numberOfItems >= 6 else { continue }
            let wid = intValue(w.atIndex(1))
            let active = intValue(w.atIndex(2))
            let b = w.atIndex(3)
            let bounds: CGRect
            if let b, b.numberOfItems == 4 {
                let l = CGFloat(intValue(b.atIndex(1))), t = CGFloat(intValue(b.atIndex(2)))
                let r = CGFloat(intValue(b.atIndex(3))), btm = CGFloat(intValue(b.atIndex(4)))
                bounds = CGRect(x: l, y: t, width: r - l, height: btm - t)
            } else {
                bounds = .zero
            }
            let ids = list(w.atIndex(4)).map(intValue)
            let titles = list(w.atIndex(5)).map { $0.stringValue ?? "" }
            let urls = list(w.atIndex(6)).map { $0.stringValue ?? "" }
            let n = min(ids.count, titles.count, urls.count)
            let tabs = (0..<n).map { ChromeTab(id: ids[$0], windowID: wid, title: titles[$0], url: urls[$0]) }
            out.append(ChromeWindow(id: wid, activeTabID: active, bounds: bounds, tabs: tabs))
        }
        return out
    }

    private lazy var idsScript = compile("""
    tell application id "com.google.Chrome" to return id of tabs of windows
    """)

    /// Highest tab id across all windows: a cheap (~6 ms) way to notice new tabs.
    func highestTabID() -> Int? {
        guard let s = idsScript, let r = run(s) else { return nil }
        var best: Int?
        func walk(_ d: NSAppleEventDescriptor) {
            if d.numberOfItems > 0 { for i in 1...d.numberOfItems { if let c = d.atIndex(i) { walk(c) } } }
            else if let v = d.stringValue.flatMap(Int.init) { best = max(best ?? v, v) }
        }
        walk(r)
        return best
    }

    /// (front window id, its active tab id)
    func activeTab() -> (window: Int, tab: Int)? {
        guard let script = activeScript, let r = run(script), r.numberOfItems == 2 else { return nil }
        return (intValue(r.atIndex(1)), intValue(r.atIndex(2)))
    }

    /// Brings the given tab to the front. Returns false if the tab no longer exists.
    @discardableResult
    func activate(_ tab: ChromeTab) -> Bool {
        let src = """
        tell application id "com.google.Chrome"
            set w to window id \(tab.windowID)
            set ids to id of tabs of w
            repeat with k from 1 to count of ids
                if (item k of ids as text) is "\(tab.id)" then
                    set active tab index of w to k
                    if minimized of w then set minimized of w to false
                    set index of w to 1
                    activate
                    return true
                end if
            end repeat
            return false
        end tell
        """
        guard let s = compile(src) else { return false }
        var err: NSDictionary?
        let r = s.executeAndReturnError(&err)
        if let err { Log.write("activate failed: \(err["NSAppleScriptErrorMessage"] ?? err)"); return false }
        return r.booleanValue
    }

    /// Current URL of one tab, or nil if it no longer exists.
    func url(of tab: ChromeTab) -> String? {
        let src = """
        tell application id "com.google.Chrome"
            set w to window id \(tab.windowID)
            repeat with t in tabs of w
                if (id of t as text) is "\(tab.id)" then return URL of t
            end repeat
            return ""
        end tell
        """
        guard let s = compile(src), let r = run(s)?.stringValue, !r.isEmpty else { return nil }
        return r
    }

    /// Closes one tab (used only for brand-new duplicate tabs).
    func close(_ tab: ChromeTab) {
        let src = """
        tell application id "com.google.Chrome"
            set w to window id \(tab.windowID)
            repeat with t in tabs of w
                if (id of t as text) is "\(tab.id)" then
                    close t
                    exit repeat
                end if
            end repeat
        end tell
        """
        if let s = compile(src) { _ = run(s) }
    }

    private lazy var frontURLScript = compile("""
    tell application id "com.google.Chrome" to return URL of active tab of front window
    """)

    /// URL of the active tab in the front window.
    func frontURL() -> String? {
        guard let s = frontURLScript else { return nil }
        return run(s)?.stringValue
    }

    /// Opens a URL as a new tab at the end of an existing window and brings it forward.
    /// Much faster than launching Chrome's binary. Returns false if the window is gone.
    func newTab(_ url: URL, inWindow windowID: Int) -> Bool {
        let escaped = url.absoluteString.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = """
        tell application id "com.google.Chrome"
            set w to window id \(windowID)
            make new tab at end of tabs of w with properties {URL:"\(escaped)"}
            if minimized of w then set minimized of w to false
            set index of w to 1
            activate
        end tell
        """
        guard let s = compile(src) else { return false }
        var err: NSDictionary?
        s.executeAndReturnError(&err)
        if let err { Log.write("newTab failed: \(err["NSAppleScriptErrorMessage"] ?? err)"); return false }
        return true
    }

    static let binary = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

    /// Opens a URL in a specific profile. If Chrome is running, the launched process hands
    /// the URL to it and exits.
    func open(_ url: URL, profile: String) {
        let args = ["--profile-directory=\(profile)", url.absoluteString]
        if pid == nil {
            // Not running: launch through LaunchServices so Chrome isn't our child process.
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.arguments = args
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
                                               configuration: cfg) { _, err in
                if let err { Log.write("launch failed: \(err)") }
            }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Chrome.binary)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { Log.write("open failed: \(error)") }
        // Make sure Chrome comes forward even when it was already running.
        NSRunningApplication.runningApplications(withBundleIdentifier: Chrome.bundleID).first?.activate()
    }

    // MARK: helpers

    private func compile(_ source: String) -> NSAppleScript? {
        let s = NSAppleScript(source: source)
        var err: NSDictionary?
        if s?.compileAndReturnError(&err) != true {
            Log.write("AppleScript compile error: \(err ?? [:])")
            return nil
        }
        return s
    }

    private var lastErrorLog = Date.distantPast

    private func run(_ script: NSAppleScript) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        let r = script.executeAndReturnError(&err)
        if let err {
            // Throttle: the poller would otherwise log every half second.
            if Date().timeIntervalSince(lastErrorLog) > 30 {
                Log.write("AppleScript error: \(err)")
                lastErrorLog = Date()
            }
            return nil
        }
        return r
    }

    private func list(_ d: NSAppleEventDescriptor?) -> [NSAppleEventDescriptor] {
        guard let d else { return [] }
        if d.numberOfItems == 0 { return [] }
        return (1...d.numberOfItems).compactMap { d.atIndex($0) }
    }

    private func intValue(_ d: NSAppleEventDescriptor?) -> Int {
        guard let d else { return 0 }
        if let s = d.stringValue, let v = Int(s) { return v }
        return Int(d.int32Value)
    }
}

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Arcify.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
