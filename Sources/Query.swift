import Foundation
import Darwin

struct QueryOptions {
    var matchCase = false
    var wholeWord = false
    var matchPath = false
    var regex = false
    var showHidden = true
}

enum TextMode { case substring, wildcard, regex, wholeWord }

final class TextTerm {
    let cpat: UnsafeMutablePointer<CChar>
    let patLen: Int
    let caseSensitive: Bool
    let mode: TextMode
    let matchPath: Bool
    let hasSlash: Bool
    var regexId: Int = -1
    let source: String

    init(_ s: String, caseSensitive: Bool, mode: TextMode, matchPath: Bool) {
        source = s
        self.caseSensitive = caseSensitive
        self.mode = mode
        let bytes: [UInt8] = (caseSensitive || mode == .regex) ? Array(s.precomposedStringWithCanonicalMapping.utf8) : Fold.fold(s)
        patLen = bytes.count
        cpat = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count + 1)
        for (k, b) in bytes.enumerated() { cpat[k] = CChar(bitPattern: b) }
        cpat[bytes.count] = 0
        self.matchPath = matchPath
        hasSlash = s.contains("/")
    }
    deinit { cpat.deallocate() }
}

final class CString {
    let p: UnsafeMutablePointer<CChar>
    let len: Int
    init(_ bytes: [UInt8]) {
        len = bytes.count
        p = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count + 1)
        for (k, b) in bytes.enumerated() { p[k] = CChar(bitPattern: b) }
        p[bytes.count] = 0
    }
    deinit { p.deallocate() }
}

indirect enum QNode {
    case and([QNode])
    case or([QNode])
    case not(QNode)
    case text(TextTerm)
    case ext([CString])
    case noExt
    case size(Int64, Int64)
    case date(Int64, Int64)
    case fileOnly
    case folderOnly
    case parent(CString)
    case infolder(CString)
    case disk(String)
    case online(Bool)
    case const(Bool)
}

final class Query {
    var root: QNode = .const(true)
    var regexTerms: [TextTerm] = []
    var needsFoldedPaths = false
    var needsOrigPaths = false
    var error: String? = nil
    var isEmpty = true
    let opts: QueryOptions

    init(text: String, filter: String, opts: QueryOptions) {
        self.opts = opts
        var parts = [QNode]()
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty {
            isEmpty = false
            if opts.regex {
                parts.append(makeText(t, mods: Mods(matchCase: opts.matchCase, path: opts.matchPath, ww: false, regex: true)))
            } else {
                parts.append(parse(t))
            }
        }
        let f = filter.trimmingCharacters(in: .whitespaces)
        if !f.isEmpty { parts.append(parse(f)) }
        if parts.count == 1 { root = parts[0] } else if parts.count > 1 { root = .and(parts) }
        for (k, r) in regexTerms.enumerated() {
            r.regexId = k
            var re = regex_t()
            let flags = REG_EXTENDED | REG_NOSUB | (r.caseSensitive ? 0 : REG_ICASE)
            if regcomp(&re, r.cpat, flags) != 0 { error = L.s("err.regex") + " " + r.source; root = .const(false) }
            regfree(&re)
        }
    }

    // MARK: - Tokenizer / parser

    private enum Tok { case word(String, Bool), or, not }

    private func tokenize(_ s: String) -> [Tok] {
        var toks = [Tok]()
        var cur = ""
        var inQuote = false
        var quotedStart = false
        var started = false
        func flush() {
            if started { toks.append(.word(cur, quotedStart)) }
            cur = ""; started = false; quotedStart = false
        }
        for ch in s {
            if ch == "\"" {
                if !started { quotedStart = true }
                started = true
                inQuote.toggle()
                continue
            }
            if inQuote { cur.append(ch); continue }
            if ch == " " || ch == "\t" { flush(); continue }
            if ch == "|" { flush(); toks.append(.or); continue }
            if ch == "!" && !started { toks.append(.not); continue }
            started = true
            cur.append(ch)
        }
        flush()
        return toks
    }

    private struct Mods {
        var matchCase: Bool
        var path: Bool
        var ww: Bool
        var regex: Bool
    }

    private func parse(_ s: String) -> QNode {
        let toks = tokenize(s)
        var pos = 0
        func unary() -> QNode? {
            guard pos < toks.count else { return nil }
            switch toks[pos] {
            case .not:
                pos += 1
                guard let u = unary() else { return nil }
                return .not(u)
            case .or:
                pos += 1
                return unary()
            case .word(let w, let q):
                pos += 1
                return atom(w, quoted: q)
            }
        }
        func orExpr() -> QNode? {
            guard var first = unary() else { return nil }
            var alts = [first]
            while pos < toks.count, case .or = toks[pos] {
                pos += 1
                if let u = unary() { alts.append(u) }
            }
            if alts.count > 1 { first = .or(alts) }
            return first
        }
        var ands = [QNode]()
        while pos < toks.count {
            if let n = orExpr() { ands.append(n) }
        }
        if ands.isEmpty { return .const(true) }
        return ands.count == 1 ? ands[0] : .and(ands)
    }

    private func atom(_ word: String, quoted: Bool) -> QNode {
        var mods = Mods(matchCase: opts.matchCase, path: opts.matchPath, ww: opts.wholeWord, regex: false)
        var w = word
        var extra = [QNode]()
        if !quoted {
            while let colon = w.firstIndex(of: ":") {
                let head = Fold.foldString(String(w[w.startIndex..<colon]))
                let rest = String(w[w.index(after: colon)...])
                switch head {
                case "case": mods.matchCase = true; w = rest; continue
                case "nocase": mods.matchCase = false; w = rest; continue
                case "path", "yol": mods.path = true; w = rest; continue
                case "nopath": mods.path = false; w = rest; continue
                case "ww", "wholeword", "tamsozcuk", "tamsözcük": mods.ww = true; w = rest; continue
                case "noww", "nowholeword": mods.ww = false; w = rest; continue
                case "regex": mods.regex = true; w = rest; continue
                case "file", "files", "dosya": extra.append(.fileOnly); w = rest; continue
                case "folder", "folders", "klasor", "klasör": extra.append(.folderOnly); w = rest; continue
                case "ext", "uzanti", "uzantı":
                    extra.append(parseExt(rest)); w = ""
                case "size", "boyut":
                    extra.append(parseSize(rest)); w = ""
                case "dm", "datemodified", "tarih", "date":
                    extra.append(parseDate(rest)); w = ""
                case "parent", "ust", "üst":
                    extra.append(.parent(CString(Fold.fold(normalizeDir(rest))))); w = ""
                    needsFoldedPaths = true
                case "infolder", "in", "konum", "klasorde", "klasörde":
                    extra.append(.infolder(CString(Fold.fold(normalizeDir(rest))))); w = ""
                    needsFoldedPaths = true
                case "disk", "vol", "volume", "surucu", "sürücü":
                    extra.append(.disk(Fold.foldString(rest))); w = ""
                case "offline", "cevrimdisi", "çevrimdışı":
                    extra.append(.online(false)); w = rest; continue
                case "online", "cevrimici", "çevrimiçi":
                    extra.append(.online(true)); w = rest; continue
                default:
                    break
                }
                break
            }
        }
        if !w.isEmpty { extra.append(makeText(w, mods: mods)) }
        if extra.isEmpty { return .const(true) }
        return extra.count == 1 ? extra[0] : .and(extra)
    }

    private func normalizeDir(_ s: String) -> String {
        var r = (s as NSString).expandingTildeInPath
        while r.count > 1 && r.hasSuffix("/") { r.removeLast() }
        if r == "/" { return "" }
        return r
    }

    private func makeText(_ s: String, mods: Mods) -> QNode {
        if s.isEmpty { return .const(true) }
        let mode: TextMode
        if mods.regex { mode = .regex }
        else if s.contains("*") || s.contains("?") { mode = .wildcard }
        else if mods.ww { mode = .wholeWord }
        else { mode = .substring }
        let path = mods.path || s.contains("/")
        let t = TextTerm(s, caseSensitive: mods.matchCase, mode: mode, matchPath: path)
        if mode == .regex { regexTerms.append(t) }
        if path {
            if t.caseSensitive || mode == .regex { needsOrigPaths = true } else { needsFoldedPaths = true }
        }
        return .text(t)
    }

    private func parseExt(_ s: String) -> QNode {
        let parts = s.split(whereSeparator: { $0 == ";" || $0 == "," || $0 == "|" })
            .map { Fold.fold(String($0).trimmingCharacters(in: CharacterSet(charactersIn: ". "))) }
            .filter { !$0.isEmpty }
        if parts.isEmpty { return .noExt }
        return .ext(parts.map { CString($0) })
    }

    // MARK: - size

    static func parseBytes(_ s: String) -> Int64? {
        var t = s.lowercased().replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        var mult: Double = 1
        let units: [(String, Double)] = [("tb", 1024.0 * 1024 * 1024 * 1024), ("gb", 1024.0 * 1024 * 1024), ("mb", 1024.0 * 1024), ("kb", 1024.0),
                                         ("t", 1024.0 * 1024 * 1024 * 1024), ("g", 1024.0 * 1024 * 1024), ("m", 1024.0 * 1024), ("k", 1024.0), ("b", 1)]
        for (u, m) in units where t.hasSuffix(u) {
            mult = m
            t.removeLast(u.count)
            break
        }
        guard let v = Double(t.trimmingCharacters(in: .whitespaces)) else { return nil }
        return Int64(v * mult)
    }

    private func parseSize(_ raw: String) -> QNode {
        let s = Fold.foldString(raw)
        let KB: Int64 = 1024, MB: Int64 = 1024 * 1024
        switch s {
        case "empty", "bos", "boş": return .size(0, 0)
        case "tiny": return .size(0, 10 * KB)
        case "small": return .size(10 * KB + 1, 100 * KB)
        case "medium": return .size(100 * KB + 1, MB)
        case "large": return .size(MB + 1, 16 * MB)
        case "huge": return .size(16 * MB + 1, 128 * MB)
        case "gigantic": return .size(128 * MB + 1, Int64.max)
        default: break
        }
        if let r = s.range(of: "..") {
            let a = Query.parseBytes(String(s[s.startIndex..<r.lowerBound])) ?? 0
            let b = Query.parseBytes(String(s[r.upperBound...])) ?? Int64.max
            return .size(a, b)
        }
        for (op, f) in [(">=", 0), ("<=", 1), (">", 2), ("<", 3), ("=", 4)] where s.hasPrefix(op) {
            guard let v = Query.parseBytes(String(s.dropFirst(op.count))) else { return .const(false) }
            switch f {
            case 0: return .size(v, Int64.max)
            case 1: return .size(0, v)
            case 2: return .size(v + 1, Int64.max)
            case 3: return .size(0, max(0, v - 1))
            default: return .size(v, v)
            }
        }
        guard let v = Query.parseBytes(s) else { return .const(false) }
        return .size(v, v)
    }

    // MARK: - date

    /// Returns [start, end) as unix seconds for a date keyword or literal.
    static func dateRange(_ raw: String) -> (Int64, Int64)? {
        let s = Fold.foldString(raw)
        let cal = Calendar.current
        let now = Date()
        func iv(_ comp: Calendar.Component, _ d: Date) -> (Int64, Int64)? {
            guard let i = cal.dateInterval(of: comp, for: d) else { return nil }
            return (Int64(i.start.timeIntervalSince1970), Int64(i.end.timeIntervalSince1970))
        }
        switch s {
        case "today", "bugun", "bugün": return iv(.day, now)
        case "yesterday", "dun", "dün": return iv(.day, cal.date(byAdding: .day, value: -1, to: now)!)
        case "thisweek", "buhafta": return iv(.weekOfYear, now)
        case "thismonth", "buay": return iv(.month, now)
        case "thisyear", "buyil", "buyıl": return iv(.year, now)
        case "lastweek", "gecenhafta", "geçenhafta": return iv(.weekOfYear, cal.date(byAdding: .weekOfYear, value: -1, to: now)!)
        case "lastmonth", "gecenay", "geçenay": return iv(.month, cal.date(byAdding: .month, value: -1, to: now)!)
        case "lastyear", "gecenyil", "geçenyıl", "gecenyıl": return iv(.year, cal.date(byAdding: .year, value: -1, to: now)!)
        default: break
        }
        // lastNdays / sonNgün etc.
        for prefix in ["last", "past", "son"] where s.hasPrefix(prefix) {
            let rest = s.dropFirst(prefix.count)
            let digits = rest.prefix { $0.isNumber }
            let unit = String(rest.dropFirst(digits.count))
            guard let n = Int(digits), n > 0 else { break }
            let comp: Calendar.Component
            switch unit {
            case "hour", "hours", "saat": comp = .hour
            case "day", "days", "gun", "gün": comp = .day
            case "week", "weeks", "hafta": comp = .weekOfYear
            case "month", "months", "ay": comp = .month
            case "year", "years", "yil", "yıl": comp = .year
            default: return nil
            }
            let start = cal.date(byAdding: comp, value: -n, to: now)!
            return (Int64(start.timeIntervalSince1970), Int64.max)
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        let formats: [(String, Calendar.Component)] = [("dd.MM.yyyy", .day), ("d.M.yyyy", .day), ("yyyy-MM-dd", .day),
                                                        ("dd/MM/yyyy", .day), ("MM.yyyy", .month), ("yyyy-MM", .month), ("yyyy", .year)]
        for (fmt, comp) in formats {
            df.dateFormat = fmt
            if let d = df.date(from: s) {
                return iv(comp, d)
            }
        }
        return nil
    }

    private func parseDate(_ raw: String) -> QNode {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let r = s.range(of: "..") {
            let a = Query.dateRange(String(s[s.startIndex..<r.lowerBound]))?.0 ?? 0
            let b = Query.dateRange(String(s[r.upperBound...]))?.1 ?? Int64.max
            return .date(a, b - 1)
        }
        for (op, f) in [(">=", 0), ("<=", 1), (">", 2), ("<", 3), ("=", 4)] where s.hasPrefix(op) {
            guard let r = Query.dateRange(String(s.dropFirst(op.count))) else { return .const(false) }
            let a = r.0, b = r.1
            switch f {
            case 0: return .date(a, Int64.max)
            case 1: return .date(Int64.min, b - 1)
            case 2: return .date(b, Int64.max)
            case 3: return .date(Int64.min, a - 1)
            default: return .date(a, b == Int64.max ? b : b - 1)
            }
        }
        guard let r = Query.dateRange(s) else { return .const(false) }
        let a = r.0, b = r.1
        return .date(a, b == Int64.max ? b : b - 1)
    }

    // MARK: - Specialization per volume

    func specialize(_ n: QNode, volumeNameFolded: String, online: Bool) -> QNode {
        switch n {
        case .and(let xs):
            var out = [QNode]()
            for x in xs {
                let s = specialize(x, volumeNameFolded: volumeNameFolded, online: online)
                if case .const(let b) = s { if !b { return .const(false) } else { continue } }
                out.append(s)
            }
            if out.isEmpty { return .const(true) }
            return out.count == 1 ? out[0] : .and(out)
        case .or(let xs):
            var out = [QNode]()
            for x in xs {
                let s = specialize(x, volumeNameFolded: volumeNameFolded, online: online)
                if case .const(let b) = s { if b { return .const(true) } else { continue } }
                out.append(s)
            }
            if out.isEmpty { return .const(false) }
            return out.count == 1 ? out[0] : .or(out)
        case .not(let x):
            let s = specialize(x, volumeNameFolded: volumeNameFolded, online: online)
            if case .const(let b) = s { return .const(!b) }
            return .not(s)
        case .disk(let name):
            if name.hasPrefix("=") { return .const(volumeNameFolded == String(name.dropFirst())) }
            return .const(volumeNameFolded.contains(name))
        case .online(let want):
            return .const(want == online)
        default:
            return n
        }
    }
}

// MARK: - Evaluation

struct EvalCtx {
    let lb: UnsafePointer<UInt8>
    let nb: UnsafePointer<UInt8>
    let lo: UnsafePointer<UInt32>
    let no: UnsafePointer<UInt32>
    let pa: UnsafePointer<Int32>
    let sz: UnsafePointer<Int64>
    let mt: UnsafePointer<Int64>
    let fl: UnsafePointer<UInt8>
    let fdOff: UnsafePointer<Int32>?
    let fdBuf: UnsafePointer<UInt8>?
    let odOff: UnsafePointer<Int32>?
    let odBuf: UnsafePointer<UInt8>?
    var scratch: UnsafeMutablePointer<UInt8>
    var scratchCap: Int
    var regexes: UnsafeMutablePointer<regex_t>?

    @inline(__always) func isWordByte(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95 || b >= 0x80
    }

    func matchStr(_ t: TextTerm, _ s: UnsafePointer<UInt8>) -> Bool {
        switch t.mode {
        case .substring:
            return strstr(cs(s), t.cpat) != nil
        case .wildcard:
            return fnmatch(t.cpat, cs(s), 0) == 0
        case .regex:
            guard let r = regexes else { return false }
            return regexec(r + t.regexId, cs(s), 0, nil, 0) == 0
        case .wholeWord:
            var p = cs(s)
            while let hit = strstr(p, t.cpat) {
                let hb = UnsafeRawPointer(hit).assumingMemoryBound(to: UInt8.self)
                let before: UInt8 = hb == s ? 0 : hb[-1]
                let after = hb[t.patLen]
                if (hb == s || !isWordByte(before)) && (after == 0 || !isWordByte(after)) { return true }
                p = UnsafePointer(hit + 1)
            }
            return false
        }
    }

    mutating func matchPath(_ t: TextTerm, _ i: Int) -> Bool {
        let folded = !(t.caseSensitive || t.mode == .regex)
        guard let offs = folded ? fdOff : odOff, let buf = folded ? fdBuf : odBuf else { return false }
        let p = Int(pa[i])
        if p < 0 { return false }
        let dOff = Int(offs[p])
        if dOff < 0 { return false }
        let dir = buf + dOff
        let namePtr = folded ? lb + Int(lo[i]) : nb + Int(no[i])
        if t.mode == .substring && !t.hasSlash {
            if strstr(cs(dir), t.cpat) != nil { return true }
            return strstr(cs(namePtr), t.cpat) != nil
        }
        let dl = strlen(cs(dir))
        let nl = strlen(cs(namePtr))
        let need = dl + nl + 2
        if need > scratchCap {
            scratch.deallocate()
            scratchCap = need * 2
            scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: scratchCap)
        }
        memcpy(scratch, dir, dl)
        scratch[dl] = 47
        memcpy(scratch + dl + 1, namePtr, nl)
        scratch[dl + 1 + nl] = 0
        return matchStr(t, UnsafePointer(scratch))
    }

    mutating func eval(_ n: QNode, _ i: Int) -> Bool {
        switch n {
        case .const(let b): return b
        case .and(let xs):
            for x in xs where !eval(x, i) { return false }
            return true
        case .or(let xs):
            for x in xs where eval(x, i) { return true }
            return false
        case .not(let x):
            return !eval(x, i)
        case .text(let t):
            if t.matchPath { return matchPath(t, i) }
            let s = (t.caseSensitive || t.mode == .regex) ? nb + Int(no[i]) : lb + Int(lo[i])
            return matchStr(t, s)
        case .fileOnly:
            return fl[i] & VolumeIndex.fDir == 0
        case .folderOnly:
            return fl[i] & VolumeIndex.fDir != 0
        case .size(let a, let b):
            if fl[i] & VolumeIndex.fDir != 0 { return false }
            let v = sz[i]
            return v >= a && v <= b
        case .date(let a, let b):
            let v = mt[i]
            return v >= a && v <= b
        case .ext(let list):
            let s = lb + Int(lo[i])
            var lastDot = -1
            var k = 0
            while s[k] != 0 { if s[k] == 46 { lastDot = k }; k += 1 }
            if lastDot < 0 { return false }
            let e = cs(s + lastDot + 1)
            for x in list where strcmp(e, x.p) == 0 { return true }
            return false
        case .noExt:
            let s = lb + Int(lo[i])
            return strchr(cs(s + 1), 46) == nil
        case .parent(let c):
            guard let offs = fdOff, let buf = fdBuf else { return false }
            let p = Int(pa[i]); if p < 0 { return false }
            let o = Int(offs[p]); if o < 0 { return false }
            return strcmp(cs(buf + o), c.p) == 0
        case .infolder(let c):
            guard let offs = fdOff, let buf = fdBuf else { return false }
            let p = Int(pa[i]); if p < 0 { return false }
            let o = Int(offs[p]); if o < 0 { return false }
            let d = buf + o
            if strncmp(cs(d), c.p, c.len) != 0 { return false }
            let nxt = d[c.len]
            return nxt == 0 || nxt == 47
        case .disk, .online:
            return true
        }
    }
}
