import Foundation
import Darwin

enum SortKey: String { case name, path, size, date, disk }

/// A result list. Holds strong references to the volume indexes it points into,
/// so rows stay valid even if a volume is rescanned meanwhile.
final class ResultSet {
    let vols: [VolumeSnapshot]
    var items: [UInt64]   // (volSlot << 40) | entryIndex

    init(vols: [VolumeSnapshot], items: [UInt64]) {
        self.vols = vols
        self.items = items
    }

    static let empty = ResultSet(vols: [], items: [])

    var count: Int { items.count }

    @inline(__always) func slot(_ row: Int) -> Int { Int(items[row] >> 40) }
    @inline(__always) func entry(_ row: Int) -> Int { Int(items[row] & 0xFF_FFFF_FFFF) }
    func volume(_ row: Int) -> VolumeSnapshot { vols[slot(row)] }

    func name(_ row: Int) -> String {
        indexLock.read { vols[slot(row)].index.name(entry(row)) }
    }
    func isDir(_ row: Int) -> Bool {
        indexLock.read { vols[slot(row)].index.isDir(entry(row)) }
    }
    func size(_ row: Int) -> Int64 {
        indexLock.read { vols[slot(row)].index.size[entry(row)] }
    }
    func mtime(_ row: Int) -> Int64 {
        indexLock.read { vols[slot(row)].index.mtime[entry(row)] }
    }
    /// Containing folder (Everything "Path" column).
    func folder(_ row: Int) -> String {
        indexLock.read {
            let v = vols[slot(row)]
            let p = Int(v.index.parent[entry(row)])
            let rel = p >= 0 ? v.index.relPath(p) : ""
            let s = v.prefix + rel
            return s.isEmpty ? "/" : s
        }
    }
    func fullPath(_ row: Int) -> String {
        indexLock.read {
            let v = vols[slot(row)]
            return v.prefix + v.index.relPath(entry(row))
        }
    }
}

struct SearchOutput {
    let online: ResultSet
    let offline: ResultSet
    let error: String?
    let total: Int
}

final class PartialBox {
    private let lock = NSLock()
    private var parts: [[Int32]]
    init(_ n: Int) { parts = [[Int32]](repeating: [], count: n) }
    func set(_ i: Int, _ v: [Int32]) { lock.lock(); parts[i] = v; lock.unlock() }
    func all() -> [[Int32]] { lock.lock(); defer { lock.unlock() }; return parts }
}

enum SearchEngine {
    static func run(text: String, filter: String, opts: QueryOptions, sort: SortKey, ascending: Bool,
                    cancelled: @escaping () -> Bool) -> SearchOutput? {
        let q = Query(text: text, filter: filter, opts: opts)
        let all = VolumeManager.shared.snapshots().filter { $0.enabled && $0.hasIndex }
        let onlineVols = all.filter { $0.online }
        let offlineVols = all.filter { !$0.online }
        var total = 0
        let out: SearchOutput? = indexLock.read {
            total = all.reduce(0) { $0 + $1.index.liveCount }
            guard let on = search(q, onlineVols, sort: sort, ascending: ascending, cancelled: cancelled),
                  let off = search(q, offlineVols, sort: sort, ascending: ascending, cancelled: cancelled) else { return nil }
            return SearchOutput(online: on, offline: off, error: q.error, total: total)
        }
        return out
    }

    private static func search(_ q: Query, _ vols: [VolumeSnapshot], sort: SortKey, ascending: Bool,
                               cancelled: () -> Bool) -> ResultSet? {
        var perVol = [[UInt64]]()
        for (slot, v) in vols.enumerated() {
            if cancelled() { return nil }
            let node = q.specialize(q.root, volumeNameFolded: Fold.foldString(v.name), online: v.online)
            if case .const(false) = node { perVol.append([]); continue }
            let hits = searchVolume(q, node, v, slot: slot, cancelled: cancelled)
            guard let h = hits else { return nil }
            perVol.append(h)
        }
        if cancelled() { return nil }
        var merged: [UInt64]
        if perVol.count == 1 { merged = perVol[0] }
        else {
            merged = []
            for list in perVol where !list.isEmpty {
                merged = merged.isEmpty ? list : mergeByName(merged, list, vols)
            }
        }
        let rs = ResultSet(vols: vols, items: merged)
        if sort != .name {
            sortResults(rs, by: sort)
        }
        if !ascending { rs.items.reverse() }
        return rs
    }

    private static func searchVolume(_ q: Query, _ node: QNode, _ v: VolumeSnapshot, slot: Int,
                                     cancelled: () -> Bool) -> [UInt64]? {
        let idx = v.index
        let order = idx.sorted
        let n = order.count
        if n == 0 { return [] }
        let tag = UInt64(slot) << 40
        let matchAll: Bool = { if case .const(true) = node { return true }; return false }()
        let hideHidden = !q.opts.showHidden

        if matchAll && !hideHidden {
            return order.map { tag | UInt64(UInt32(bitPattern: $0)) }
        }

        let fd = q.needsFoldedPaths ? idx.dirPaths(folded: true, prefix: v.prefix) : (off: [Int32](), buf: [UInt8]())
        let od = q.needsOrigPaths ? idx.dirPaths(folded: false, prefix: v.prefix) : (off: [Int32](), buf: [UInt8]())
        let regexSources = q.regexTerms

        let chunks = max(1, min(64, n / 20000))
        let chunkSize = (n + chunks - 1) / chunks
        let box = PartialBox(chunks)

        idx.lowers.withUnsafeBufferPointer { lb in
        idx.names.withUnsafeBufferPointer { nb in
        idx.lowerOff.withUnsafeBufferPointer { lo in
        idx.nameOff.withUnsafeBufferPointer { no in
        idx.parent.withUnsafeBufferPointer { pa in
        idx.size.withUnsafeBufferPointer { sz in
        idx.mtime.withUnsafeBufferPointer { mt in
        idx.flags.withUnsafeBufferPointer { fl in
        fd.off.withUnsafeBufferPointer { fdo in
        fd.buf.withUnsafeBufferPointer { fdb in
        od.off.withUnsafeBufferPointer { odo in
        od.buf.withUnsafeBufferPointer { odb in
        order.withUnsafeBufferPointer { ord in
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let start = c * chunkSize
                let end = min(n, start + chunkSize)
                if start >= end { return }
                var regs: UnsafeMutablePointer<regex_t>? = nil
                if !regexSources.isEmpty {
                    let r = UnsafeMutablePointer<regex_t>.allocate(capacity: regexSources.count)
                    for (k, t) in regexSources.enumerated() {
                        r[k] = regex_t()
                        let flags = REG_EXTENDED | REG_NOSUB | (t.caseSensitive ? 0 : REG_ICASE)
                        _ = regcomp(r + k, t.cpat, flags)
                    }
                    regs = r
                }
                var ctx = EvalCtx(lb: lb.baseAddress!, nb: nb.baseAddress!, lo: lo.baseAddress!, no: no.baseAddress!,
                                  pa: pa.baseAddress!, sz: sz.baseAddress!, mt: mt.baseAddress!, fl: fl.baseAddress!,
                                  fdOff: fdo.baseAddress, fdBuf: fdb.baseAddress, odOff: odo.baseAddress, odBuf: odb.baseAddress,
                                  scratch: UnsafeMutablePointer<UInt8>.allocate(capacity: 4096), scratchCap: 4096,
                                  regexes: regs)
                var local = [Int32]()
                local.reserveCapacity(64)
                var k = start
                while k < end {
                    if (k - start) & 0x3FFF == 0 && cancelled() { break }
                    let i = Int(ord[k])
                    k += 1
                    let f = fl[i]
                    if f & VolumeIndex.fDeleted != 0 { continue }
                    if hideHidden {
                        var hidden = false
                        var x = i
                        while x >= 0 {
                            if fl[x] & VolumeIndex.fHidden != 0 { hidden = true; break }
                            x = Int(pa[x])
                        }
                        if hidden { continue }
                    }
                    if ctx.eval(node, i) { local.append(Int32(i)) }
                }
                ctx.scratch.deallocate()
                if let r = regs {
                    for k in 0..<regexSources.count { regfree(r + k) }
                    r.deallocate()
                }
                box.set(c, local)
            }
        }}}}}}}}}}}}}
        if cancelled() { return nil }
        var out = [UInt64]()
        let partial = box.all()
        out.reserveCapacity(partial.reduce(0) { $0 + $1.count })
        for p in partial { for i in p { out.append(tag | UInt64(UInt32(bitPattern: i))) } }
        return out
    }

    private static func mergeByName(_ a: [UInt64], _ b: [UInt64], _ vols: [VolumeSnapshot]) -> [UInt64] {
        var out = [UInt64]()
        out.reserveCapacity(a.count + b.count)
        // Cache base pointers per slot
        var bases = [UnsafePointer<UInt8>]()
        var offs = [UnsafePointer<UInt32>]()
        var keep = [Any]()
        for v in vols {
            let l = v.index.lowers
            let o = v.index.lowerOff
            keep.append(l); keep.append(o)
            bases.append(l.withUnsafeBufferPointer { $0.baseAddress! })
            offs.append(o.withUnsafeBufferPointer { $0.baseAddress! })
        }
        func key(_ x: UInt64) -> UnsafePointer<CChar> {
            let s = Int(x >> 40), i = Int(x & 0xFF_FFFF_FFFF)
            return cs(bases[s] + Int(offs[s][i]))
        }
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if strcmp(key(b[j]), key(a[i])) < 0 { out.append(b[j]); j += 1 } else { out.append(a[i]); i += 1 }
        }
        if i < a.count { out.append(contentsOf: a[i...]) }
        if j < b.count { out.append(contentsOf: b[j...]) }
        withExtendedLifetime(keep) {}
        return out
    }

    private static func sortResults(_ rs: ResultSet, by key: SortKey) {
        let vols = rs.vols
        switch key {
        case .name:
            return
        case .size:
            var keys = [Int64](repeating: 0, count: rs.count)
            for r in 0..<rs.count {
                let v = vols[rs.slot(r)].index, e = rs.entry(r)
                keys[r] = v.isDir(e) ? -1 : v.size[e]
            }
            let perm = (0..<rs.count).sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }
            rs.items = perm.map { rs.items[$0] }
        case .date:
            var keys = [Int64](repeating: 0, count: rs.count)
            for r in 0..<rs.count { keys[r] = vols[rs.slot(r)].index.mtime[rs.entry(r)] }
            let perm = (0..<rs.count).sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }
            rs.items = perm.map { rs.items[$0] }
        case .disk:
            let perm = (0..<rs.count).sorted {
                let a = vols[rs.slot($0)].name, b = vols[rs.slot($1)].name
                if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
                return $0 < $1
            }
            rs.items = perm.map { rs.items[$0] }
        case .path:
            // folded folder path, then name (already name-ordered so stable tie-break by position)
            var cache = [Int: (off: [Int32], buf: [UInt8])]()
            for (s, v) in vols.enumerated() { cache[s] = v.index.dirPaths(folded: true, prefix: v.prefix) }
            var keys = [String](repeating: "", count: rs.count)
            for r in 0..<rs.count {
                let s = rs.slot(r)
                let v = vols[s].index
                let p = Int(v.parent[rs.entry(r)])
                guard p >= 0, let c = cache[s] else { continue }
                let o = Int(c.off[p])
                if o < 0 { continue }
                keys[r] = c.buf.withUnsafeBufferPointer { String(cString: cs($0.baseAddress! + o)) }
            }
            let perm = (0..<rs.count).sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }
            rs.items = perm.map { rs.items[$0] }
        }
    }
}
