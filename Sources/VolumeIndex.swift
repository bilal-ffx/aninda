import Foundation
import Darwin

struct ScanOptions {
    var excludePaths: [String] = []      // absolute paths (prefix-free exact dir match)
    var excludeNames: [String] = []      // fnmatch patterns on names
    var skipTopLevel: Set<String> = []   // names skipped directly under the volume root
}

/// Flat, append-only in-memory index for one volume. Entries are never physically
/// removed while the app runs (only flagged), so indices held by result sets stay valid.
final class VolumeIndex {
    static let fDir: UInt8 = 1, fDeleted: UInt8 = 2, fHidden: UInt8 = 4, fRoot: UInt8 = 8

    var names = [UInt8]()
    var lowers = [UInt8]()
    var nameOff = [UInt32]()
    var lowerOff = [UInt32]()
    var parent = [Int32]()
    var size = [Int64]()
    var mtime = [Int64]()
    var flags = [UInt8]()
    var sorted = [Int32]()          // live entries sorted by folded name
    var version = 0
    var deletedCount = 0
    var children: [Int32: [Int32]]? = nil

    // dir path cache
    private let cacheLock = NSLock()
    private var cacheKey = ""
    private var cacheOff = [Int32]()
    private var cacheBuf = [UInt8]()
    private var cacheKeyO = ""
    private var cacheOffO = [Int32]()
    private var cacheBufO = [UInt8]()

    var count: Int { parent.count }
    var liveCount: Int { sorted.count }

    init() {}

    static func emptyVolume() -> VolumeIndex {
        let v = VolumeIndex()
        v.appendEntry(name: [], parent: -1, size: 0, mtime: 0, flags: fDir | fRoot)
        return v
    }

    // MARK: - Append

    @discardableResult
    func appendEntry(nameBuf: UnsafeBufferPointer<UInt8>, parent p: Int32, size s: Int64, mtime m: Int64, flags f: UInt8) -> Int32 {
        let idx = Int32(parent.count)
        nameOff.append(UInt32(names.count))
        names.append(contentsOf: nameBuf)
        names.append(0)
        lowerOff.append(UInt32(lowers.count))
        Fold.appendFolded(nameBuf, to: &lowers)
        lowers.append(0)
        parent.append(p)
        size.append(s)
        mtime.append(m)
        var fl = f
        if nameBuf.count > 0 && nameBuf[0] == 46 /* . */ { fl |= VolumeIndex.fHidden }
        flags.append(fl)
        if children != nil && p >= 0 {
            children![p, default: []].append(idx)
        }
        return idx
    }

    @discardableResult
    func appendEntry(name: [UInt8], parent p: Int32, size s: Int64, mtime m: Int64, flags f: UInt8) -> Int32 {
        name.withUnsafeBufferPointer { appendEntry(nameBuf: $0, parent: p, size: s, mtime: m, flags: f) }
    }

    // MARK: - Accessors

    @inline(__always) func isDir(_ i: Int) -> Bool { flags[i] & VolumeIndex.fDir != 0 }
    @inline(__always) func isDeleted(_ i: Int) -> Bool { flags[i] & VolumeIndex.fDeleted != 0 }

    func name(_ i: Int) -> String {
        names.withUnsafeBufferPointer { String(cString: cs($0.baseAddress! + Int(nameOff[i]))) }
    }

    func nameBytes(_ i: Int) -> [UInt8] {
        names.withUnsafeBufferPointer { nb -> [UInt8] in
            let start = Int(nameOff[i])
            var end = start
            while nb[end] != 0 { end += 1 }
            return Array(nb[start..<end])
        }
    }

    /// Path relative to volume root, beginning with "/" ("" for the root itself).
    func relPath(_ i: Int) -> String {
        var comps = [String]()
        var x = i
        while x >= 0 && flags[x] & VolumeIndex.fRoot == 0 {
            comps.append(name(x))
            x = Int(parent[x])
        }
        if comps.isEmpty { return "" }
        return "/" + comps.reversed().joined(separator: "/")
    }

    // MARK: - Sorting

    @inline(__always) static func cmp(_ lb: UnsafePointer<UInt8>, _ lo: UnsafeBufferPointer<UInt32>, _ a: Int32, _ b: Int32) -> Bool {
        let c = strcmp(cs(lb + Int(lo[Int(a)])), cs(lb + Int(lo[Int(b)])))
        if c != 0 { return c < 0 }
        return a < b
    }

    func buildSorted() {
        var idx = [Int32]()
        idx.reserveCapacity(count)
        for i in 0..<count where flags[i] & (VolumeIndex.fDeleted | VolumeIndex.fRoot) == 0 {
            idx.append(Int32(i))
        }
        lowers.withUnsafeBufferPointer { lb in
            lowerOff.withUnsafeBufferPointer { lo in
                let base = lb.baseAddress!
                idx.sort { VolumeIndex.cmp(base, lo, $0, $1) }
            }
        }
        sorted = idx
    }

    /// Re-establishes `sorted` after a batch of additions / deletions.
    func finalizeBatch(added: [Int32], hadDeletions: Bool) {
        var keep = sorted
        if hadDeletions {
            keep = sorted.filter { flags[Int($0)] & VolumeIndex.fDeleted == 0 }
        }
        var add = added.filter { flags[Int($0)] & (VolumeIndex.fDeleted | VolumeIndex.fRoot) == 0 }
        if add.isEmpty {
            sorted = keep
            version += 1
            return
        }
        lowers.withUnsafeBufferPointer { lb in
            lowerOff.withUnsafeBufferPointer { lo in
                let base = lb.baseAddress!
                add.sort { VolumeIndex.cmp(base, lo, $0, $1) }
                var out = [Int32]()
                out.reserveCapacity(keep.count + add.count)
                var i = 0, j = 0
                while i < keep.count && j < add.count {
                    if VolumeIndex.cmp(base, lo, add[j], keep[i]) { out.append(add[j]); j += 1 }
                    else { out.append(keep[i]); i += 1 }
                }
                if i < keep.count { out.append(contentsOf: keep[i...]) }
                if j < add.count { out.append(contentsOf: add[j...]) }
                sorted = out
            }
        }
        version += 1
    }

    /// Exact (folded) filename lookup via binary search on the name-sorted order.
    func findExact(folded key: [UInt8]) -> [Int32] {
        var k = key
        k.append(0)
        let order = sorted
        return lowers.withUnsafeBufferPointer { lb -> [Int32] in
            lowerOff.withUnsafeBufferPointer { offs -> [Int32] in
                k.withUnsafeBufferPointer { kb -> [Int32] in
                    guard let base = lb.baseAddress, let kbase = kb.baseAddress else { return [] }
                    let kp = cs(kbase)
                    var a = 0, b = order.count
                    while a < b {
                        let mid = (a + b) / 2
                        if strcmp(cs(base + Int(offs[Int(order[mid])])), kp) < 0 { a = mid + 1 } else { b = mid }
                    }
                    var out = [Int32]()
                    var i = a
                    while i < order.count && strcmp(cs(base + Int(offs[Int(order[i])])), kp) == 0 {
                        out.append(order[i])
                        i += 1
                    }
                    return out
                }
            }
        }
    }

    /// All live entries whose folded name starts with `prefix` (binary search + forward scan).
    func findPrefix(folded prefix: [UInt8], limit: Int) -> [Int32] {
        let order = sorted
        let plen = prefix.count
        var k = prefix
        k.append(0)
        return lowers.withUnsafeBufferPointer { lb -> [Int32] in
            lowerOff.withUnsafeBufferPointer { offs -> [Int32] in
                k.withUnsafeBufferPointer { kb -> [Int32] in
                    guard let base = lb.baseAddress, let kbase = kb.baseAddress else { return [] }
                    let kp = cs(kbase)
                    var a = 0, b = order.count
                    while a < b {
                        let mid = (a + b) / 2
                        if strcmp(cs(base + Int(offs[Int(order[mid])])), kp) < 0 { a = mid + 1 } else { b = mid }
                    }
                    var out = [Int32]()
                    var i = a
                    while i < order.count && out.count < limit && strncmp(cs(base + Int(offs[Int(order[i])])), kp, plen) == 0 {
                        out.append(order[i])
                        i += 1
                    }
                    return out
                }
            }
        }
    }

    // MARK: - Tree helpers (used by live updates, only on the index queue)

    func ensureChildren() {
        if children != nil { return }
        var ch = [Int32: [Int32]]()
        for i in 0..<count where flags[i] & VolumeIndex.fDeleted == 0 {
            let p = parent[i]
            if p >= 0 { ch[p, default: []].append(Int32(i)) }
        }
        children = ch
    }

    func findChild(of d: Int32, name: [UInt8]) -> Int32? {
        ensureChildren()
        guard let ch = children![d] else { return nil }
        return names.withUnsafeBufferPointer { nb -> Int32? in
            for c in ch {
                let off = Int(nameOff[Int(c)])
                var ok = true
                var k = 0
                while k < name.count {
                    if nb[off + k] != name[k] { ok = false; break }
                    k += 1
                }
                if ok && nb[off + name.count] == 0 { return c }
            }
            return nil
        }
    }

    /// Looks up an entry by path relative to the volume root.
    func lookup(rel: String) -> Int32? {
        var cur: Int32 = 0
        for comp in rel.split(separator: "/", omittingEmptySubsequences: true) {
            guard let c = findChild(of: cur, name: Array(String(comp).utf8)) else {
                // fall back to canonical-equivalent comparison (NFC vs NFD names)
                ensureChildren()
                let target = String(comp)
                var found: Int32? = nil
                for c in children![cur] ?? [] where name(Int(c)) == target { found = c; break }
                guard let f = found else { return nil }
                cur = f
                continue
            }
            cur = c
        }
        return cur
    }

    func markDeleted(_ i: Int32) {
        ensureChildren()
        var stack = [i]
        while let x = stack.popLast() {
            if flags[Int(x)] & VolumeIndex.fDeleted != 0 { continue }
            flags[Int(x)] |= VolumeIndex.fDeleted
            deletedCount += 1
            if let ch = children![x] {
                stack.append(contentsOf: ch)
                children![x] = nil
            }
        }
        let p = parent[Int(i)]
        if p >= 0 { children![p]?.removeAll { $0 == i } }
    }

    /// Appends a privately scanned subtree under `parentIdx`. Returns new indices.
    func graft(_ sub: VolumeIndex, under parentIdx: Int32) -> [Int32] {
        let base = Int32(count)
        var added = [Int32]()
        added.reserveCapacity(sub.count)
        let nameBase = UInt32(names.count)
        let lowerBase = UInt32(lowers.count)
        names.append(contentsOf: sub.names)
        lowers.append(contentsOf: sub.lowers)
        for j in 0..<sub.count {
            let newIdx = base + Int32(j)
            let p: Int32 = j == 0 ? parentIdx : base + sub.parent[j]
            nameOff.append(nameBase + sub.nameOff[j])
            lowerOff.append(lowerBase + sub.lowerOff[j])
            parent.append(p)
            size.append(sub.size[j])
            mtime.append(sub.mtime[j])
            var f = sub.flags[j]
            if j == 0 { f &= ~VolumeIndex.fRoot }
            flags.append(f)
            if children != nil {
                if f & VolumeIndex.fDeleted == 0 { children![p, default: []].append(newIdx) }
            }
            added.append(newIdx)
        }
        return added
    }

    // MARK: - Directory path cache (for path matching)

    /// Returns full paths (prefix + rel) of every live directory, indexed by entry.
    func dirPaths(folded: Bool, prefix: String) -> (off: [Int32], buf: [UInt8]) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        let key = "\(version)|\(count)|\(prefix)"
        if folded, key == cacheKey { return (cacheOff, cacheBuf) }
        if !folded, key == cacheKeyO { return (cacheOffO, cacheBufO) }
        var off = [Int32](repeating: -1, count: count)
        var buf = [UInt8]()
        buf.reserveCapacity(count * 16)
        let pre: [UInt8] = folded ? Fold.fold(prefix) : Array(prefix.utf8)
        var lens = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            let f = flags[i]
            if f & VolumeIndex.fDir == 0 || f & VolumeIndex.fDeleted != 0 { continue }
            let start = buf.count
            if f & VolumeIndex.fRoot != 0 {
                buf.append(contentsOf: pre)
            } else {
                let p = Int(parent[i])
                let po = Int(off[p])
                if po < 0 { continue }
                let pl = Int(lens[p])
                let tmp = Array(buf[po..<(po + pl)])
                buf.append(contentsOf: tmp)
                buf.append(47) // "/"
                let src = folded ? lowers : names
                var k = Int(folded ? lowerOff[i] : nameOff[i])
                while src[k] != 0 { buf.append(src[k]); k += 1 }
            }
            off[i] = Int32(start)
            lens[i] = Int32(buf.count - start)
            buf.append(0)
        }
        if folded { cacheKey = key; cacheOff = off; cacheBuf = buf }
        else { cacheKeyO = key; cacheOffO = off; cacheBufO = buf }
        return (off, buf)
    }

    // MARK: - Scanning

    static func scan(path: String, rootName: [UInt8], rootFlags: UInt8, opts: ScanOptions,
                     progress: ((Int) -> Void)? = nil, cancelled: (() -> Bool)? = nil) -> VolumeIndex {
        let idx = VolumeIndex()
        var rst = stat()
        var rootM: Int64 = 0
        if lstat(path, &rst) == 0 { rootM = mtimeOf(rst) }
        idx.appendEntry(name: rootName, parent: -1, size: 0, mtime: rootM, flags: rootFlags)

        let exPaths: [[CChar]] = opts.excludePaths.map { Array($0.utf8CString) }
        let exNames: [[CChar]] = opts.excludeNames.filter { !$0.isEmpty }.map { Array($0.utf8CString) }
        let skipTop: [[CChar]] = opts.skipTopLevel.map { Array($0.utf8CString) }

        guard let cpath = strdup(path) else { return idx }
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return idx }
        defer { fts_close(fts) }

        var stack: [Int32] = [0]
        var n = 0
        while let ent = fts_read(fts) {
            let e = ent.pointee
            let level = Int(e.fts_level)
            let info = Int32(e.fts_info)
            if level == 0 || info == FTS_DP { continue }
            n += 1
            if n & 4095 == 0 {
                if cancelled?() == true { break }
                progress?(idx.count)
            }
            guard let pathPtr = e.fts_path else { continue }
            let pathLen = Int(e.fts_pathlen)
            let nameLen = Int(e.fts_namelen)
            let namePtrC = pathPtr + (pathLen - nameLen)
            let isDirEntry = info == FTS_D || info == FTS_DNR || info == FTS_DC

            // exclusions
            var excluded = false
            if isDirEntry {
                for ex in exPaths where ex.withUnsafeBufferPointer({ strcmp($0.baseAddress!, pathPtr) == 0 }) {
                    excluded = true; break
                }
                if !excluded && level == 1 {
                    for s in skipTop where s.withUnsafeBufferPointer({ strcmp($0.baseAddress!, namePtrC) == 0 }) {
                        excluded = true; break
                    }
                }
            }
            if !excluded {
                for pat in exNames where pat.withUnsafeBufferPointer({ fnmatch($0.baseAddress!, namePtrC, 0) == 0 }) {
                    excluded = true; break
                }
            }
            if excluded {
                if info == FTS_D { _ = fts_set(fts, ent, FTS_SKIP) }
                continue
            }

            if level - 1 >= stack.count { continue }
            let p = stack[level - 1]
            var sz: Int64 = 0
            var mt: Int64 = 0
            var fl: UInt8 = isDirEntry ? VolumeIndex.fDir : 0
            if info != FTS_NS && info != FTS_NSOK, let sp = e.fts_statp {
                let st = sp.pointee
                if !isDirEntry { sz = Int64(st.st_size) }
                mt = mtimeOf(st)
                if st.st_flags & UInt32(UF_HIDDEN) != 0 { fl |= VolumeIndex.fHidden }
            }
            let nameBuf = UnsafeBufferPointer(start: UnsafeRawPointer(namePtrC).assumingMemoryBound(to: UInt8.self), count: nameLen)
            let newIdx = idx.appendEntry(nameBuf: nameBuf, parent: p, size: sz, mtime: mt, flags: fl)
            if info == FTS_D {
                if level < stack.count { stack[level] = newIdx } else { stack.append(newIdx) }
            }
        }
        progress?(idx.count)
        idx.buildSorted()
        return idx
    }

    // MARK: - Persistence

    private static let magic: UInt32 = 0x31444E41 // "AND1"

    func save(to url: URL) throws {
        // compact
        var map = [Int32](repeating: -1, count: count)
        var nNames = [UInt8](), nLowers = [UInt8]()
        nNames.reserveCapacity(names.count); nLowers.reserveCapacity(lowers.count)
        var nNameOff = [UInt32](), nLowerOff = [UInt32](), nParent = [Int32]()
        var nSize = [Int64](), nMtime = [Int64](), nFlags = [UInt8]()
        var c: Int32 = 0
        for i in 0..<count {
            if flags[i] & VolumeIndex.fDeleted != 0 { continue }
            let p = parent[i]
            let np: Int32 = p < 0 ? -1 : map[Int(p)]
            if p >= 0 && np < 0 { continue }
            map[i] = c
            c += 1
            nNameOff.append(UInt32(nNames.count))
            var k = Int(nameOff[i]); while names[k] != 0 { nNames.append(names[k]); k += 1 }; nNames.append(0)
            nLowerOff.append(UInt32(nLowers.count))
            k = Int(lowerOff[i]); while lowers[k] != 0 { nLowers.append(lowers[k]); k += 1 }; nLowers.append(0)
            nParent.append(np); nSize.append(size[i]); nMtime.append(mtime[i]); nFlags.append(flags[i])
        }
        var nSorted = [Int32]()
        nSorted.reserveCapacity(sorted.count)
        for s in sorted { let m = map[Int(s)]; if m >= 0 { nSorted.append(m) } }

        var data = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { data.append(contentsOf: $0) } }
        func putArr<T>(_ a: [T]) { a.withUnsafeBufferPointer { data.append($0) } }
        put(VolumeIndex.magic); put(UInt32(1))
        put(UInt64(c)); put(UInt64(nNames.count)); put(UInt64(nLowers.count)); put(UInt64(nSorted.count))
        putArr(nSize); putArr(nMtime)
        putArr(nNameOff); putArr(nLowerOff); putArr(nParent); putArr(nSorted)
        putArr(nFlags); putArr(nNames); putArr(nLowers)
        let tmp = url.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        _ = try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }

    static func load(from url: URL) -> VolumeIndex? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 40 else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> VolumeIndex? in
            guard let base = raw.baseAddress else { return nil }
            var pos = 0
            func get64() -> UInt64 {
                var r: UInt64 = 0
                memcpy(&r, base + pos, 8)
                pos += 8
                return r
            }
            func get32() -> UInt32 {
                var r: UInt32 = 0
                memcpy(&r, base + pos, 4)
                pos += 4
                return r
            }
            func arr<T>(_ t: T.Type, _ n: Int) -> [T]? {
                let bytes = n * MemoryLayout<T>.stride
                if pos + bytes > raw.count { return nil }
                let a = [T](unsafeUninitializedCapacity: n) { buf, initialized in
                    if n > 0 { memcpy(buf.baseAddress!, base + pos, bytes) }
                    initialized = n
                }
                pos += bytes
                return a
            }
            guard get32() == magic, get32() == 1 else { return nil }
            let n = Int(get64()), nn = Int(get64()), nl = Int(get64()), ns = Int(get64())
            let v = VolumeIndex()
            guard let s = arr(Int64.self, n), let m = arr(Int64.self, n),
                  let no = arr(UInt32.self, n), let lo = arr(UInt32.self, n),
                  let p = arr(Int32.self, n), let so = arr(Int32.self, ns),
                  let f = arr(UInt8.self, n), let nm = arr(UInt8.self, nn), let lw = arr(UInt8.self, nl) else { return nil }
            v.size = s; v.mtime = m; v.nameOff = no; v.lowerOff = lo; v.parent = p; v.sorted = so
            v.flags = f; v.names = nm; v.lowers = lw
            if n == 0 { return nil }
            return v
        }
    }
}
