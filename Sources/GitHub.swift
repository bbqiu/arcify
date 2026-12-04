import Foundation

struct PullRequest {
    let number: Int
    let title: String
    let url: String
    let repo: String
    let isDraft: Bool
}

/// Read-only PR queues through the GitHub CLI (`gh`), using its existing login.
/// Mirrors ~/github-pr-live-groups/native_host.py.
enum GitHub {
    static let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }

    struct Queues { var mine: [PullRequest]; var reviews: [PullRequest] }

    enum Failure: Error, CustomStringConvertible {
        case notInstalled, notLoggedIn, failed(String)
        var description: String {
            switch self {
            case .notInstalled: return "GitHub CLI not installed"
            case .notLoggedIn: return "Sign in: run gh auth login"
            case .failed: return "GitHub request failed"
            }
        }
    }

    private static let search = """
    query($q: String!) { search(query: $q, type: ISSUE, first: 50) {
      nodes { ... on PullRequest { number title url isDraft repository { nameWithOwner } } } } }
    """

    /// The signed-in GitHub login, or nil. Call off the main thread.
    static func login() -> String? {
        guard case .success(let out) = run(["api", "--hostname", "github.com", "user", "--jq", ".login"]) else { return nil }
        let s = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// Call off the main thread. `organization` limits results to one org when set.
    static func fetch(organization: String = "") -> Result<Queues, Failure> {
        guard gh != nil else { return .failure(.notInstalled) }
        switch run(["api", "--hostname", "github.com", "user", "--jq", ".login"]) {
        case .failure(let f): return .failure(f)
        case .success(let out):
            let login = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard login.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                return .failure(.failed("unexpected login"))
            }
            let org = organization.trimmingCharacters(in: .whitespaces)
            let scope = org.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil ? " org:\(org)" : ""
            let base = "is:pr is:open archived:false\(scope)"
            let mine = query("\(base) author:\(login) sort:updated-desc")
            let reviews = query("\(base) review-requested:\(login) sort:updated-desc")
            switch (mine, reviews) {
            case let (.success(m), .success(r)): return .success(Queues(mine: m, reviews: r))
            case let (.failure(f), _), let (_, .failure(f)): return .failure(f)
            }
        }
    }

    private static func query(_ q: String) -> Result<[PullRequest], Failure> {
        switch run(["api", "--hostname", "github.com", "graphql", "-f", "query=\(search)", "-f", "q=\(q)"]) {
        case .failure(let f): return .failure(f)
        case .success(let data):
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let d = json["data"] as? [String: Any], let s = d["search"] as? [String: Any],
                  let nodes = s["nodes"] as? [[String: Any]] else { return .failure(.failed("bad response")) }
            return .success(nodes.compactMap { n in
                guard let num = n["number"] as? Int, let title = n["title"] as? String, let url = n["url"] as? String,
                      let repo = (n["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
                return PullRequest(number: num, title: title, url: url, repo: repo, isDraft: n["isDraft"] as? Bool ?? false)
            })
        }
    }

    private static func run(_ args: [String]) -> Result<Data, Failure> {
        guard let gh else { return .failure(.notInstalled) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"; env["NO_COLOR"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return .failure(.failed("\(error)")) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let lower = errText.lowercased()
            if lower.contains("auth login") || lower.contains("not logged") || lower.contains("401") { return .failure(.notLoggedIn) }
            return .failure(.failed(errText))
        }
        return .success(data)
    }
}
