import Foundation

/// Pure-logic checks, run with `TabSwitcher --selftest`.
enum SelfTest {
    static func run() -> Bool {
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "ok   \(name)" : "FAIL \(name)")
            if !ok { failures += 1 }
        }
        func tab(_ id: Int) -> ChromeTab { ChromeTab(id: id, windowID: 1, title: "t\(id)", url: "https://x/\(id)") }

        let tabs = [1, 2, 3, 4, 5].map(tab)
        check(orderTabs(tabs, mru: [3, 1], currentID: 1).map(\.id) == [1, 3, 2, 4, 5], "current first, then recency, then window order")
        check(orderTabs(tabs, mru: [], currentID: nil).map(\.id) == [1, 2, 3, 4, 5], "no history keeps window order")
        check(orderTabs(tabs, mru: [9, 4], currentID: 2).map(\.id) == [2, 4, 1, 3, 5], "closed tabs in history are ignored")
        check(orderTabs(tabs, mru: [5, 5, 2], currentID: 5).map(\.id) == [5, 2, 1, 3, 4], "duplicate history entries")

        let m = MRU(limit: 3)
        [1, 2, 3, 2, 4].forEach(m.touch)
        check(m.order == [4, 2, 3], "MRU moves to front and caps length")

        check(wrapIndex(-1, count: 5) == 4, "wrap backward")
        check(wrapIndex(5, count: 5) == 0, "wrap forward")
        check(wrapIndex(3, count: 0) == 0, "wrap empty")

        check(containsWord("Work", "work"), "word match is case-insensitive")
        check(containsWord("Profile: oss (Alex)", "oss"), "word match inside label")
        check(!containsWord("Close", "os"), "single-letter-ish names are too short")
        check(!containsWord("Crossroads", "oss"), "no substring match inside words")
        check(containsWord("Arc — work", "Arc — work"), "names with punctuation")

        check(ChromeTab(id: 1, windowID: 1, title: "", url: "https://www.github.com/a").host == "github.com", "host strips www")
        check(ChromeTab(id: 1, windowID: 1, title: "", url: "chrome://newtab/").host == "newtab", "chrome:// host")

        print(failures == 0 ? "all passed" : "\(failures) failed")
        return failures == 0
    }
}

enum SelfTest2 {
    static func run() -> Bool {
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "ok   \(name)" : "FAIL \(name)")
            if !ok { failures += 1 }
        }
        enum P { static let personal = "Profile 2", work = "Profile 1" }
        var settings = ArcifySettings()
        settings.rules = ArcifySettings.exampleRules
        settings.defaultProfile = P.work
        func r(_ s: String) -> String { settings.route(URL(string: s)!).profile }
        check(ruleMatches("https://www.Example.com", URL(string: "https://sub.example.com/x")!), "pattern ignores scheme/www, matches subdomain")
        check(!ruleMatches("github.com/a/b", URL(string: "https://github.com/a")!), "pattern needs all its segments")
        check(ruleMatches("github.com/x-*", URL(string: "https://github.com/x-eng/repo")!), "wildcard segment")
        check(!ruleMatches("github.com/x-*", URL(string: "https://github.com/x")!), "wildcard needs its prefix")
        check(r("https://github.com/oss-project/oss-project/pull/1") == P.personal, "route exact repo")
        check(r("https://github.com/OSS-Project/OSS-Project") == P.personal, "route is case-insensitive")
        check(r("https://github.com/oss-project/other") == P.work, "route other repo of that owner -> default")
        check(r("https://github.com/my-name/anything") == P.personal, "route owner/* ")
        check(r("https://github.com/acme-eng/monorepo") == P.work, "route wildcard owner")
        check(r("https://github.com/acme") == P.work, "wildcard needs its suffix; falls to default")
        check(r("https://acme.atlassian.net/browse/X-1") == P.work, "route domain")
        check(r("https://news.ycombinator.com/item?id=1") == P.personal, "route domain with query")
        check(r("https://sub.news.ycombinator.com/") == P.personal, "route subdomain")
        check(r("https://notycombinator.com") == P.work, "route lookalike domain -> default")
        check(r("https://example.com/") == P.work, "route unmatched -> default")
        settings.routingEnabled = false
        check(r("https://news.ycombinator.com/") == P.work, "routing off -> default")
        check(ArcifySettings().rules.isEmpty, "new installs start with no rules")

        func t(_ id: Int, _ url: String) -> ChromeTab { ChromeTab(id: id, windowID: 1, title: "", url: url) }
        let tabs = [t(1, "https://a.com/x?q=1"), t(2, "https://a.com/x?q=2"), t(3, "https://a.com/x?q=1"), t(9, "https://a.com/x?q=1")]
        check(matchingTab(t(9, "https://a.com/x?q=1"), in: tabs, mru: [3, 1])?.id == 3, "dup picks most recent older match")
        check(matchingTab(t(9, "https://a.com/x?q=1"), in: tabs, mru: [1])?.id == 1, "dup respects recency")
        check(matchingTab(t(9, "https://a.com/x?q=3"), in: tabs, mru: []) == nil, "dup: query string matters")
        check(matchingTab(t(9, "https://a.com/x#y"), in: [t(1, "https://a.com/x")], mru: []) == nil, "dup: fragment matters")
        check(matchingTab(t(1, "https://a.com/x?q=1"), in: tabs, mru: []) == nil, "dup never targets a newer tab")
        check(matchingTab(t(9, "chrome://newtab/"), in: [t(1, "chrome://newtab/")], mru: []) == nil, "dup ignores non-web tabs")
        check(matchingTab(t(9, "https://u:p@a.com/"), in: [t(1, "https://u:p@a.com/")], mru: []) == nil, "dup ignores credential URLs")
        let w = [t(1, "https://a.com/x"), t(9, "https://a.com/x"), t(2, "https://b.com/")]
        check(isExplicitDuplicate(t(9, "https://a.com/x"), windowTabs: w), "Chrome Duplicate (copy right after original) is kept")
        let w2 = [t(1, "https://a.com/x"), t(2, "https://b.com/"), t(9, "https://a.com/x")]
        check(!isExplicitDuplicate(t(9, "https://a.com/x"), windowTabs: w2), "link opened next to a different page is still deduped")
        check(!isExplicitDuplicate(t(9, "https://a.com/x"), windowTabs: [t(9, "https://a.com/x")]), "first tab is not a duplicate")
        print(failures == 0 ? "all passed" : "\(failures) failed")
        return failures == 0
    }
}

enum SelfTest3 {
    static func run() -> Bool {
        let m = MRU()
        [1, 2, 3].forEach(m.touch)          // used 1, 2, then 3 (current)
        [7, 8].forEach(m.touch)             // two new tabs opened in the background
        m.touch(3)                          // still on tab 3
        let tabs = [1, 2, 3, 7, 8].map { ChromeTab(id: $0, windowID: 1, title: "", url: "") }
        let order = orderTabs(tabs, mru: m.order, currentID: 3).map(\.id)
        let ok = order == [3, 8, 7, 2, 1]
        print(ok ? "ok   new tabs come right after the current tab" : "FAIL new tab order \(order)")
        return ok
    }
}
