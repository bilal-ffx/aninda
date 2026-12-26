import Foundation
import Darwin

/// Tiny localhost-only HTTP/JSON API used by the Premiere Pro relink panel.
///   GET  /ping                       -> app info + volumes
///   POST /relink  {"items":[{"id","path","name"}]}  -> best match per item
///   GET  /search?q=...&limit=50      -> general search (online + offline)
final class LocalServer {
    static let shared = LocalServer()
    static let port: UInt16 = 47321
    private var started = false

    func start() {
        if started { return }
        started = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "aninda.server"
        t.start()
    }

    private func acceptLoop() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(LocalServer.port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard r == 0, listen(fd, 32) == 0 else {
            NSLog("Aninda: local server could not bind port \(LocalServer.port)")
            close(fd)
            return
        }
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { continue }
            DispatchQueue.global(qos: .userInitiated).async { self.serve(c) }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var tv = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var buf = [UInt8]()
        var tmp = [UInt8](repeating: 0, count: 65536)
        var headerEnd = -1
        let crlf2: [UInt8] = [13, 10, 13, 10]
        while headerEnd < 0 {
            let n = tmp.withUnsafeMutableBytes { read(c, $0.baseAddress, 65536) }
            if n <= 0 { return }
            buf.append(contentsOf: tmp[0..<n])
            if buf.count >= 4 {
                for i in 0...(buf.count - 4) where buf[i] == crlf2[0] && buf[i + 1] == crlf2[1] && buf[i + 2] == crlf2[2] && buf[i + 3] == crlf2[3] {
                    headerEnd = i
                    break
                }
            }
            if buf.count > 1 << 20 { return }
        }
        let head = String(decoding: buf[0..<headerEnd], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return }
        let method = String(requestLine[0])
        let target = String(requestLine[1])
        var headers = [String: String]()
        for l in lines {
            if let colon = l.firstIndex(of: ":") {
                headers[l[l.startIndex..<colon].lowercased()] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        // Block browsers / DNS rebinding: only local tools (Node, curl) may talk to us.
        if let origin = headers["origin"], origin.hasPrefix("http") {
            respond(c, 403, ["error": "forbidden"]); return
        }
        let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "127.0.0.1:\(LocalServer.port)", "localhost:\(LocalServer.port)"]
        if let host = headers["host"], !allowedHosts.contains(host.lowercased()) {
            respond(c, 403, ["error": "forbidden"]); return
        }
        let cl = Int(headers["content-length"] ?? "0") ?? 0
        if cl > 64 << 20 { return }
        let bodyStart = headerEnd + 4
        while buf.count - bodyStart < cl {
            let n = tmp.withUnsafeMutableBytes { read(c, $0.baseAddress, 65536) }
            if n <= 0 { break }
            buf.append(contentsOf: tmp[0..<n])
        }
        let body = Data(buf[bodyStart..<min(buf.count, bodyStart + cl)])

        let comps = URLComponents(string: "http://localhost" + target)
        let path = comps?.path ?? "/"
        var query = [String: String]()
        for qi in comps?.queryItems ?? [] { query[qi.name] = qi.value ?? "" }

        switch (method, path) {
        case ("GET", "/ping"):
            let vols = VolumeManager.shared.snapshots().map { v -> [String: Any] in
                ["name": v.name, "online": v.online, "objects": v.count, "scanning": v.scanning, "enabled": v.enabled]
            }
            respond(c, 200, ["app": "Aninda", "version": 1, "language": L.lang.rawValue, "volumes": vols])
        case ("POST", "/relink"):
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]] else {
                respond(c, 400, ["error": "bad request"]); return
            }
            let t0 = Date()
            let results = RelinkService.resolve(items)
            respond(c, 200, ["results": results, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        case ("GET", "/search"):
            let q = query["q"] ?? ""
            let limit = min(1000, Int(query["limit"] ?? "50") ?? 50)
            let ext = (query["ext"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            respond(c, 200, ["results": RelinkService.search(q, ext: ext, limit: limit)])
        default:
            respond(c, 404, ["error": "not found"])
        }
    }

    private func respond(_ c: Int32, _ status: Int, _ obj: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        let reason = status == 200 ? "OK" : (status == 404 ? "Not Found" : (status == 403 ? "Forbidden" : "Bad Request"))
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(data)
        out.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(c, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

enum RelinkService {
    struct Cand {
        let path: String
        let disk: String
        let online: Bool
        let size: Int64
        let mtime: Int64
        let score: Int
        let parent: String
    }

    /// Premiere / Adobe cache and sidecar files — never valid relink targets.
    static let junkExts: Set<String> = ["ims", "pek", "cfa", "xmp", "mcdb", "pkf", "prmdc", "mpgindex", "prv", "idx", "thm",
                                        "lrv", "xml", "db", "sqlite", "ds_store", "tmp", "part", "crdownload", "aep",
                                        "prproj", "prel", "plist"]
    static let junkDirs = ["/media cache/", "/media cache files/", "/peak files/", "/adobe/common/", "/.trash/",
                           "/.trashes/", "/.fseventsd/", "/.spotlight-v100/", "/caches/"]

    static func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }

    static func isJunk(_ path: String) -> Bool {
        if junkExts.contains(ext(path)) { return true }
        let l = path.lowercased() + "/"
        return junkDirs.contains { l.contains($0) }
    }

    private static func comps(_ p: String) -> [String] {
        p.split(separator: "/").map { Fold.foldString(String($0)) }
    }

    /// Number of trailing path components (excluding the file name) shared by two paths.
    private static func suffixScore(_ a: [String], _ b: [String]) -> Int {
        var i = a.count - 2, j = b.count - 2, n = 0
        while i >= 0 && j >= 0 && a[i] == b[j] { n += 1; i -= 1; j -= 1 }
        return n
    }

    static func candidates(name: String, original: String) -> [Cand] {
        let wantExt = ext(name)
        let key = Fold.fold(name)
        let origComps = comps(original)
        var out = [Cand]()
        let vols = VolumeManager.shared.snapshots().filter { $0.enabled && $0.hasIndex }
        indexLock.read {
            for v in vols {
                // With an extension: exact name. Without one: "<name>.<anything>" (stem match).
                let hits = wantExt.isEmpty ? v.index.findPrefix(folded: key + [46], limit: 4000) : v.index.findExact(folded: key)
                for e in hits {
                    let i = Int(e)
                    if v.index.isDeleted(i) || v.index.isDir(i) { continue }
                    let full = v.prefix + v.index.relPath(i)
                    if isJunk(full) { continue }
                    if wantExt.isEmpty {
                        // only "<stem>.<ext>" — no second dot (e.g. "clip.mp4.ims")
                        let rest = (full as NSString).lastPathComponent.dropFirst(name.count + 1)
                        if rest.isEmpty || rest.contains(".") { continue }
                    } else if ext(full) != wantExt {
                        continue
                    }
                    let p = Int(v.index.parent[i])
                    let parent = v.prefix + (p >= 0 ? v.index.relPath(p) : "")
                    out.append(Cand(path: full, disk: v.name, online: v.online, size: v.index.size[i],
                                    mtime: v.index.mtime[i], score: suffixScore(origComps, comps(full)), parent: parent))
                }
            }
        }
        out.sort { a, b in
            if a.online != b.online { return a.online }
            if a.score != b.score { return a.score > b.score }
            return a.mtime > b.mtime
        }
        return out
    }

    private static func candDict(_ c: Cand) -> [String: Any] {
        ["path": c.path, "disk": c.disk, "online": c.online, "size": c.size, "mtime": c.mtime, "score": c.score]
    }

    static func resolve(_ items: [[String: Any]]) -> [[String: Any]] {
        struct Pending { let id: String; let orig: String; let origParent: String; let cands: [Cand] }
        var pend = [Pending]()
        for it in items {
            let id = (it["id"] as? String) ?? ""
            let orig = ((it["path"] as? String) ?? "").replacingOccurrences(of: "\\", with: "/")  // Windows paths
            var name = (it["name"] as? String) ?? ""
            let fromPath = (orig as NSString).lastPathComponent
            if !fromPath.isEmpty && !ext(fromPath).isEmpty { name = fromPath }
            if name.isEmpty { continue }
            let cands = candidates(name: name, original: orig)
            pend.append(Pending(id: id, orig: orig, origParent: Fold.foldString((orig as NSString).deletingLastPathComponent), cands: cands))
        }
        // Learn folder moves from unambiguous matches: old folder -> new folder
        var folderMap = [String: String]()
        for p in pend {
            let on = p.cands.filter { $0.online }
            if on.count == 1 || (on.count > 1 && on[0].score > on[1].score) {
                if folderMap[p.origParent] == nil { folderMap[p.origParent] = on[0].parent }
            }
        }
        var results = [[String: Any]]()
        for p in pend {
            let on = p.cands.filter { $0.online }
            var r: [String: Any] = ["id": p.id]
            r["candidates"] = p.cands.prefix(12).map { candDict($0) }
            if on.isEmpty {
                if let off = p.cands.first {
                    r["status"] = "offline"
                    r["disk"] = off.disk
                    r["path"] = off.path
                } else {
                    r["status"] = "missing"
                }
            } else if on.count == 1 || on[0].score > on[1].score {
                r["status"] = "found"
                r["path"] = on[0].path
            } else if let target = folderMap[p.origParent], let hit = on.first(where: { $0.parent == target }) {
                r["status"] = "found"
                r["path"] = hit.path
            } else {
                r["status"] = "multiple"
                r["path"] = on[0].path
            }
            results.append(r)
        }
        return results
    }

    static func search(_ q: String, ext: String, limit: Int) -> [[String: Any]] {
        let filter = ext.isEmpty ? "file:" : "file: ext:\(ext)"
        guard let out = SearchEngine.run(text: q, filter: filter, opts: QueryOptions(), sort: .name, ascending: true,
                                         cancelled: { false }) else { return [] }
        var res = [[String: Any]]()
        for (rs, online) in [(out.online, true), (out.offline, false)] {
            var n = 0
            var row = 0
            while row < rs.count && n < limit {
                let p = rs.fullPath(row)
                if !isJunk(p) {
                    res.append(["path": p, "disk": rs.volume(row).name, "online": online,
                                "size": rs.size(row), "mtime": rs.mtime(row)])
                    n += 1
                }
                row += 1
            }
        }
        return res
    }
}
