import AppKit
import SQLite3

/// Reads favicons from Chrome's local "Favicons" databases (all profiles).
/// Nothing is fetched from the network.
final class Favicons {
    private var iconByURL: [String: Int64] = [:]
    private var iconByHost: [String: Int64] = [:]
    private var imageData: [Int64: Data] = [:]
    private var cache: [Int64: NSImage] = [:]
    private(set) var lastReload = Date.distantPast
    private var reloading = false

    private let chromeDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome")

    func reloadIfStale(maxAge: TimeInterval = 120) {
        if Date().timeIntervalSince(lastReload) > maxAge { reload() }
    }

    func reload() {
        guard !reloading else { return }
        reloading = true
        let dir = chromeDir
        DispatchQueue.global(qos: .utility).async {
            var byURL: [String: Int64] = [:], byHost: [String: Int64] = [:], data: [Int64: Data] = [:]
            var nextID: Int64 = 1
            let profiles = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for p in profiles where p == "Default" || p.hasPrefix("Profile ") {
                let db = dir.appendingPathComponent(p).appendingPathComponent("Favicons")
                guard FileManager.default.fileExists(atPath: db.path) else { continue }
                Favicons.load(db: db, byURL: &byURL, byHost: &byHost, data: &data, nextID: &nextID)
            }
            DispatchQueue.main.async {
                self.iconByURL = byURL; self.iconByHost = byHost; self.imageData = data
                self.cache.removeAll(); self.lastReload = Date(); self.reloading = false
            }
        }
    }

    func image(for tab: ChromeTab) -> NSImage? {
        let key = iconByURL[tab.url] ?? iconByHost[tab.host]
        guard let key else { return nil }
        if let img = cache[key] { return img }
        guard let d = imageData[key], let img = NSImage(data: d) else { return nil }
        cache[key] = img
        return img
    }

    /// Copies the live database (Chrome keeps it locked) and reads it read-only.
    private static func load(db: URL, byURL: inout [String: Int64], byHost: inout [String: Int64],
                             data: inout [Int64: Data], nextID: inout Int64) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("tabswitcher-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let copy = tmp.appendingPathComponent("Favicons")
        do { try FileManager.default.copyItem(at: db, to: copy) } catch { return }
        for suffix in ["-wal", "-journal"] {
            let side = URL(fileURLWithPath: db.path + suffix)
            if FileManager.default.fileExists(atPath: side.path) {
                try? FileManager.default.copyItem(at: side, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }

        var handle: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h = handle else { return }
        defer { sqlite3_close(h) }

        // Best bitmap per icon: the smallest one that is at least 32px, else the largest.
        var localToGlobal: [Int64: Int64] = [:]
        var bestWidth: [Int64: Int32] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(h, "SELECT icon_id, width, image_data FROM favicon_bitmaps", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let local = sqlite3_column_int64(stmt, 0)
                let w = sqlite3_column_int(stmt, 1)
                let better: Bool
                if let cur = bestWidth[local] {
                    better = (w >= 32 && (cur < 32 || w < cur)) || (cur < 32 && w > cur)
                } else { better = true }
                guard better, let blob = sqlite3_column_blob(stmt, 2) else { continue }
                let bytes = Int(sqlite3_column_bytes(stmt, 2))
                let global = localToGlobal[local] ?? { defer { nextID += 1 }; return nextID }()
                localToGlobal[local] = global
                bestWidth[local] = w
                data[global] = Data(bytes: blob, count: bytes)
            }
        }
        sqlite3_finalize(stmt)

        if sqlite3_prepare_v2(h, "SELECT page_url, icon_id FROM icon_mapping", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let c = sqlite3_column_text(stmt, 0),
                      let global = localToGlobal[sqlite3_column_int64(stmt, 1)] else { continue }
                let page = String(cString: c)
                byURL[page] = global
                if let host = URL(string: page)?.host {
                    let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                    if byHost[h] == nil { byHost[h] = global }
                }
            }
        }
        sqlite3_finalize(stmt)
    }
}

