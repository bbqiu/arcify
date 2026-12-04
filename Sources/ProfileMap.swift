import Foundation

/// Maps Chrome window ids to profile folders by finding each window id in the
/// profile's own session files (Profile N/Sessions/Session_*). Chrome records
/// every window it opens there within a few seconds. No extra permissions needed.
final class ProfileMap {
    private let chromeDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome")
    private var cache: [Int: String] = [:]
    private var lastScan = Date.distantPast

    /// Call off the main thread. Returns a profile folder for each window it can place.
    func profiles(for windowIDs: [Int]) -> [Int: String] {
        let unknown = windowIDs.filter { cache[$0] == nil }
        if !unknown.isEmpty, Date().timeIntervalSince(lastScan) > 2 {
            lastScan = Date()
            scan(unknown)
        }
        var out: [Int: String] = [:]
        for id in windowIDs { if let p = cache[id] { out[id] = p } }
        return out
    }

    private func scan(_ ids: [Int]) {
        let fm = FileManager.default
        let profiles = ((try? fm.contentsOfDirectory(atPath: chromeDir.path)) ?? [])
            .filter { $0 == "Default" || $0.hasPrefix("Profile ") }
        var remaining = Set(ids)
        for profile in profiles where !remaining.isEmpty {
            let dir = chromeDir.appendingPathComponent(profile).appendingPathComponent("Sessions")
            let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("Session_") }
            for file in files where !remaining.isEmpty {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(file), options: .mappedIfSafe) else { continue }
                for id in remaining where ProfileMap.contains(data, id) {
                    cache[id] = profile
                    remaining.remove(id)
                }
            }
        }
    }

    /// True when `data` contains `id` as a little-endian 32-bit integer.
    static func contains(_ data: Data, _ id: Int) -> Bool {
        var v = Int32(truncatingIfNeeded: id).littleEndian
        let needle = withUnsafeBytes(of: &v) { Data($0) }
        return data.range(of: needle) != nil
    }
}
