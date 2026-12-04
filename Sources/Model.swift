import Foundation

/// One Chrome tab as reported by Chrome's scripting interface.
struct ChromeTab: Identifiable, Hashable {
    let id: Int          // Chrome's tab id (stable for the browser session)
    let windowID: Int
    let title: String
    let url: String

    var host: String {
        guard let h = URL(string: url)?.host, !h.isEmpty else { return url }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}

/// A Chrome window with its tabs, front-to-back order preserved by the caller.
struct ChromeWindow {
    let id: Int
    let activeTabID: Int
    let bounds: CGRect   // top-left origin, global screen coordinates
    let tabs: [ChromeTab]
}

/// Most-recently-used tab history (most recent first).
final class MRU {
    private(set) var order: [Int] = []
    private let limit: Int

    init(limit: Int = 1000) { self.limit = limit }

    func touch(_ id: Int) {
        if order.first == id { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        if order.count > limit { order.removeLast(order.count - limit) }
    }
}

/// Orders tabs for the switcher: the current tab first, then by recency,
/// then any never-visited tabs in window/tab order.
func orderTabs(_ tabs: [ChromeTab], mru: [Int], currentID: Int?) -> [ChromeTab] {
    var rank: [Int: Int] = [:]
    for (i, id) in mru.enumerated() where rank[id] == nil { rank[id] = i }
    let indexed = Array(tabs.enumerated())
    let sorted = indexed.sorted { a, b in
        let aCur = a.element.id == currentID, bCur = b.element.id == currentID
        if aCur != bCur { return aCur }
        switch (rank[a.element.id], rank[b.element.id]) {
        case let (x?, y?): return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a.offset < b.offset
        }
    }
    return sorted.map(\.element)
}

/// Wraps a selection index around the list.
func wrapIndex(_ i: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    return ((i % count) + count) % count
}

/// True when `text` contains `name` as a whole word (case-insensitive).
func containsWord(_ text: String, _ name: String) -> Bool {
    let n = name.trimmingCharacters(in: .whitespaces)
    guard n.count >= 2 else { return false }
    let pattern = "(^|[^\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: n) + "($|[^\\p{L}\\p{N}])"
    return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
}

// MARK: - Link routing

/// A routing rule pattern is a host, optionally followed by path segments:
///   "example.com"             the domain and its subdomains
///   "github.com/acme"         that first path segment (any repo under it)
///   "github.com/acme/widgets" those exact leading segments
///   "github.com/acme-*"       `*` matches any characters within one segment
/// Matching is case-insensitive. A leading "https://" or "www." in the pattern is ignored.
func ruleMatches(_ pattern: String, _ url: URL) -> Bool {
    var p = pattern.trimmingCharacters(in: .whitespaces).lowercased()
    for prefix in ["https://", "http://"] where p.hasPrefix(prefix) { p.removeFirst(prefix.count) }
    let parts = p.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard var host = parts.first, !host.isEmpty else { return false }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    let urlHost = (url.host ?? "").lowercased()
    guard glob(host, urlHost) || urlHost.hasSuffix("." + host) else { return false }
    let want = parts.dropFirst()
    let have = url.path.lowercased().split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard have.count >= want.count else { return false }
    return zip(want, have).allSatisfy { glob($0, $1) }
}

/// `*` wildcard match for a single segment.
func glob(_ pattern: String, _ text: String) -> Bool {
    guard pattern.contains("*") else { return pattern == text }
    let regex = "^" + pattern.split(separator: "*", omittingEmptySubsequences: false)
        .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: ".*") + "$"
    return text.range(of: regex, options: .regularExpression) != nil
}
// MARK: - Duplicate tabs (ported from chrome-arc-essentials/extension/model.js)

/// The URL used for duplicate matching: http(s) only, no embedded credentials.
/// Query strings and fragments stay significant.
func webURL(_ value: String) -> String? {
    guard let u = URL(string: value), let scheme = u.scheme?.lowercased(),
          scheme == "http" || scheme == "https", u.user == nil, u.password == nil, u.host != nil else { return nil }
    return value
}

/// An older tab with exactly the same web URL as `incoming`, preferring the most recently used.
func matchingTab(_ incoming: ChromeTab, in tabs: [ChromeTab], mru: [Int]) -> ChromeTab? {
    guard let value = webURL(incoming.url) else { return nil }
    let candidates = tabs.filter { $0.id != incoming.id && $0.id < incoming.id && webURL($0.url) == value }
    let rank = Dictionary(mru.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    return candidates.min { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
}

/// Chrome's "Duplicate" puts the copy right after the original, so a new tab whose left
/// neighbor has the same URL was duplicated on purpose and is left alone. (A link to some
/// other open page opens next to the page you clicked it in, whose URL is different.)
func isExplicitDuplicate(_ tab: ChromeTab, windowTabs: [ChromeTab]) -> Bool {
    guard let i = windowTabs.firstIndex(where: { $0.id == tab.id }), i > 0 else { return false }
    return windowTabs[i - 1].url == tab.url
}
