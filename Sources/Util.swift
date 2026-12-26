import Foundation
import Darwin

@inline(__always) func cs(_ p: UnsafePointer<UInt8>) -> UnsafePointer<CChar> {
    UnsafeRawPointer(p).assumingMemoryBound(to: CChar.self)
}

@inline(__always) func mtimeOf(_ st: stat) -> Int64 {
    Int64(st.st_mtimespec.tv_sec)
}

/// Case / Turkish-dotless-i / normalization folding used for case-insensitive search.
enum Fold {
    static func fold(_ s: String) -> [UInt8] {
        var r = s.precomposedStringWithCanonicalMapping.lowercased()
        if r.contains("\u{0307}") { r = r.replacingOccurrences(of: "\u{0307}", with: "") }
        if r.contains("ı") { r = r.replacingOccurrences(of: "ı", with: "i") }
        return Array(r.utf8)
    }

    static func foldString(_ s: String) -> String {
        String(decoding: fold(s), as: UTF8.self)
    }

    /// Appends folded bytes of `buf` to `out` (no terminator).
    static func appendFolded(_ buf: UnsafeBufferPointer<UInt8>, to out: inout [UInt8]) {
        var ascii = true
        for b in buf where b >= 0x80 { ascii = false; break }
        if ascii {
            for b in buf {
                out.append((b >= 65 && b <= 90) ? b + 32 : b)
            }
        } else {
            let s = String(decoding: buf, as: UTF8.self)
            out.append(contentsOf: fold(s))
        }
    }
}

/// Simple pthread read/write lock guarding all index data.
final class RWLock {
    private var lock = pthread_rwlock_t()
    init() { pthread_rwlock_init(&lock, nil) }
    deinit { pthread_rwlock_destroy(&lock) }
    @inline(__always) func read<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_rdlock(&lock); defer { pthread_rwlock_unlock(&lock) }
        return try body()
    }
    @inline(__always) func write<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_wrlock(&lock); defer { pthread_rwlock_unlock(&lock) }
        return try body()
    }
}

let indexLock = RWLock()

enum Fmt {
    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = L.locale
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// Everything-style size column: whole KB, rounded up.
    static func sizeKB(_ bytes: Int64) -> String {
        let kb = bytes == 0 ? 0 : (bytes + 1023) / 1024
        return number(Int(kb)) + " KB"
    }

    static func sizeHuman(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f
    }()

    static func date(_ secs: Int64) -> String {
        if secs <= 0 { return "" }
        return dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(secs)))
    }

    static func dateLong(_ d: Date?) -> String {
        guard let d = d else { return "—" }
        return dateFormatter.string(from: d)
    }
}
