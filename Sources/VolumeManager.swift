import Foundation
import AppKit
import CoreServices
import NetFS

enum VolumeKind: String, Codable {
    case system, internalDisk, external, network
}

final class ScanState {
    private let l = NSLock()
    private var _cancelled = false
    private var _progress = 0
    var cancelled: Bool { l.lock(); defer { l.unlock() }; return _cancelled }
    func cancel() { l.lock(); _cancelled = true; l.unlock() }
    var progress: Int {
        get { l.lock(); defer { l.unlock() }; return _progress }
        set { l.lock(); _progress = newValue; l.unlock() }
    }
}

final class Volume {
    let id: String
    var name: String
    var kind: VolumeKind
    var mountPath: String?
    var lastMountPath: String
    var lastSeen: Date
    var lastScan: Date?
    var enabled: Bool
    var remountURL: String?
    var lastEventId: UInt64 = 0
    var index: VolumeIndex = VolumeIndex.emptyVolume()
    var hasIndex = false
    var scan: ScanState? = nil
    var dirty = false
    var stream: FSEventStreamRef? = nil
    var pending = [String: Bool]()

    init(id: String, name: String, kind: VolumeKind, mountPath: String?, enabled: Bool) {
        self.id = id
        self.name = name
        self.kind = kind
        self.mountPath = mountPath
        self.lastMountPath = mountPath ?? "/"
        self.lastSeen = Date()
        self.enabled = enabled
    }

    var isOnline: Bool { mountPath != nil }
    /// Prefix prepended to index-relative paths ("" for the boot volume).
    var prefix: String {
        let p = mountPath ?? lastMountPath
        return p == "/" ? "" : p
    }
    var fileURL: URL {
        let safe = id.map { c -> Character in
            (c.isLetter || c.isNumber || c == "-") ? c : "_"
        }
        return Settings.supportDir.appendingPathComponent("vol-" + String(safe) + ".idx")
    }
}

struct VolumeMeta: Codable {
    var id: String
    var name: String
    var kind: VolumeKind
    var lastMountPath: String
    var lastSeen: Date
    var lastScan: Date?
    var enabled: Bool
    var remountURL: String?
    var lastEventId: UInt64
}

/// Immutable view of a volume handed to search / UI code.
struct VolumeSnapshot {
    let id: String
    let name: String
    let kind: VolumeKind
    let online: Bool
    let enabled: Bool
    let prefix: String
    let index: VolumeIndex
    let count: Int
    let scanning: Bool
    let progress: Int
    let lastScan: Date?
    let lastSeen: Date
    let hasIndex: Bool
}

struct MountInfo {
    let id: String
    let name: String
    let path: String
    let kind: VolumeKind
    let remountURL: String?
}

private final class StreamBox {
    let volumeId: String
    init(_ id: String) { volumeId = id }
}

private let fsCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, eventIds in
    guard let info = info else { return }
    let box = Unmanaged<StreamBox>.fromOpaque(info).takeUnretainedValue()
    let arr = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
    var paths = [String]()
    var flags = [UInt32]()
    var ids = [UInt64]()
    for i in 0..<numEvents {
        paths.append((arr[i] as? String) ?? "")
        flags.append(eventFlags[i])
        ids.append(eventIds[i])
    }
    VolumeManager.shared.handleEvents(volumeId: box.volumeId, paths: paths, flags: flags, ids: ids)
}

final class VolumeManager {
    static let shared = VolumeManager()

    let indexQueue = DispatchQueue(label: "aninda.index", qos: .userInitiated)
    private let scanQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private var volumes = [Volume]()       // guarded by indexLock (write on indexQueue)
    private var boxes = [String: StreamBox]()
    private var timers = [Timer]()
    private var notifyScheduled = false    // main thread only

    static let systemExcludes = ["/Volumes", "/System/Volumes", "/dev", "/net", "/home", "/Network",
                                 "/private/var/vm", "/cores", "/.vol", "/.Spotlight-V100", "/.fseventsd"]
    static let skipTopLevel: Set<String> = [".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100",
                                             ".TemporaryItems", ".Trashes", ".MobileBackups"]

    // MARK: - Public API

    func start() {
        indexQueue.async {
            self.loadMetas()
            self.notifyVolumesChanged()
            for v in self.volumes {
                if let idx = VolumeIndex.load(from: v.fileURL) {
                    indexLock.write { v.index = idx; v.hasIndex = true }
                    self.notifyIndexChanged()
                }
            }
            self.refreshMounts(initial: true)
            self.mountSavedShares(allowUI: false)
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: nil) { [weak self] _ in
            self?.indexQueue.asyncAfter(deadline: .now() + 1.0) { self?.refreshMounts(initial: false) }
        }
        nc.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: nil) { [weak self] note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            self?.cancelScans(atPath: url.path)
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: nil) { [weak self] _ in
            self?.indexQueue.async { self?.refreshMounts(initial: false) }
        }
        nc.addObserver(forName: NSWorkspace.didRenameVolumeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.indexQueue.async { self?.refreshMounts(initial: false) }
        }
        DispatchQueue.main.async {
            let save = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                self?.indexQueue.async { self?.saveDirty() }
            }
            let net = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
                self?.indexQueue.async { self?.checkNetworkRescans() }
            }
            self.timers = [save, net]
        }
    }

    func snapshots() -> [VolumeSnapshot] {
        indexLock.read {
            volumes.map { v in
                VolumeSnapshot(id: v.id, name: v.name, kind: v.kind, online: v.isOnline, enabled: v.enabled,
                               prefix: v.prefix, index: v.index, count: v.index.liveCount,
                               scanning: v.scan != nil, progress: v.scan?.progress ?? 0,
                               lastScan: v.lastScan, lastSeen: v.lastSeen, hasIndex: v.hasIndex)
            }
        }
    }

    func rescan(id: String) {
        indexQueue.async {
            guard let v = self.volume(id) else { return }
            if v.isOnline && v.enabled { self.fullScan(v) }
        }
    }

    func rescanAll() {
        indexQueue.async {
            for v in self.volumes where v.isOnline && v.enabled { self.fullScan(v) }
        }
    }

    func setEnabled(id: String, _ on: Bool) {
        indexQueue.async {
            guard let v = self.volume(id) else { return }
            indexLock.write { v.enabled = on }
            if on {
                if v.isOnline { self.startVolume(v, initial: false) }
            } else {
                v.scan?.cancel()
                self.stopStream(v)
            }
            self.saveMetas()
            self.notifyVolumesChanged()
            self.notifyIndexChanged()
        }
    }

    func forget(id: String) {
        indexQueue.async {
            guard let v = self.volume(id) else { return }
            v.scan?.cancel()
            self.stopStream(v)
            indexLock.write { self.volumes.removeAll { $0.id == id } }
            try? FileManager.default.removeItem(at: v.fileURL)
            self.saveMetas()
            self.notifyVolumesChanged()
            self.notifyIndexChanged()
        }
    }

    /// Called on quit: persists everything synchronously.
    func saveAllSync() {
        indexQueue.sync {
            for v in volumes { v.scan?.cancel() }
            saveDirty()
        }
    }

    func mountShare(_ urlString: String, allowUI: Bool) {
        guard let url = URL(string: urlString) else { return }
        let open = NSMutableDictionary()
        open["UIOption"] = allowUI ? "AllowUI" : "NoUI"
        var requestID: AsyncRequestID? = nil
        _ = NetFSMountURLAsync(url as CFURL, nil, nil, nil, open as CFMutableDictionary, nil, &requestID,
                               DispatchQueue.main) { status, _, _ in
            if status == 0 {
                self.indexQueue.asyncAfter(deadline: .now() + 1.0) { self.refreshMounts(initial: false) }
            }
        }
    }

    func mountSavedShares(allowUI: Bool) {
        let mounted = indexLock.read { Set(volumes.compactMap { $0.isOnline ? $0.remountURL?.lowercased() : nil }) }
        for s in Settings.networkShares where !mounted.contains(where: { Self.sameShare($0, s) }) {
            DispatchQueue.main.async { self.mountShare(s, allowUI: allowUI) }
        }
    }

    static func sameShare(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            guard let u = URL(string: s) else { return s.lowercased() }
            return ((u.host ?? "") + u.path).lowercased()
        }
        return key(a) == key(b)
    }

    // MARK: - Internals (indexQueue)

    private func volume(_ id: String) -> Volume? { volumes.first { $0.id == id } }

    private func cancelScans(atPath path: String) {
        indexQueue.async {
            for v in self.volumes where v.mountPath == path { v.scan?.cancel() }
        }
    }

    private func loadMetas() {
        let url = Settings.supportDir.appendingPathComponent("volumes.json")
        guard let data = try? Data(contentsOf: url),
              let metas = try? JSONDecoder().decode([VolumeMeta].self, from: data) else { return }
        let vs = metas.map { m -> Volume in
            let v = Volume(id: m.id, name: m.name, kind: m.kind, mountPath: nil, enabled: m.enabled)
            v.lastMountPath = m.lastMountPath
            v.lastSeen = m.lastSeen
            v.lastScan = m.lastScan
            v.remountURL = m.remountURL
            v.lastEventId = m.lastEventId
            return v
        }
        indexLock.write { volumes = vs }
    }

    private func saveMetas() {
        let metas = volumes.map {
            VolumeMeta(id: $0.id, name: $0.name, kind: $0.kind, lastMountPath: $0.lastMountPath,
                       lastSeen: $0.lastSeen, lastScan: $0.lastScan, enabled: $0.enabled,
                       remountURL: $0.remountURL, lastEventId: $0.lastEventId)
        }
        if let data = try? JSONEncoder().encode(metas) {
            try? data.write(to: Settings.supportDir.appendingPathComponent("volumes.json"), options: .atomic)
        }
    }

    private func saveDirty() {
        for v in volumes where v.dirty && v.hasIndex {
            do {
                try v.index.save(to: v.fileURL)
                v.dirty = false
            } catch {
                NSLog("Aninda: save failed for \(v.name): \(error)")
            }
        }
        saveMetas()
    }

    private func currentMounts() -> [MountInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey, .volumeIsLocalKey, .volumeIsInternalKey,
                                      .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeURLForRemountingKey,
                                      .volumeIsReadOnlyKey, .volumeTotalCapacityKey, .volumeIsRootFileSystemKey]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                               options: [.skipHiddenVolumes]) else { return [] }
        var out = [MountInfo]()
        let fm = FileManager.default
        for url in urls {
            let path = url.path
            if path != "/" && !path.hasPrefix("/Volumes/") { continue }
            let rv = try? url.resourceValues(forKeys: Set(keys))
            let isRoot = (rv?.volumeIsRootFileSystem ?? false) || path == "/"
            let name = rv?.volumeName ?? url.lastPathComponent
            let local = rv?.volumeIsLocal ?? true
            let readOnly = rv?.volumeIsReadOnly ?? false
            let cap = rv?.volumeTotalCapacity ?? 0
            if !isRoot {
                if fm.fileExists(atPath: path + "/Backups.backupdb") { continue }           // Time Machine (HFS)
                if name.lowercased().contains("time machine") { continue }
                if local && readOnly && cap > 0 && cap < 8_000_000_000 { continue }        // installer images
            }
            let kind: VolumeKind
            if isRoot { kind = .system }
            else if !local { kind = .network }
            else if (rv?.volumeIsInternal ?? false) && !(rv?.volumeIsRemovable ?? false) && !(rv?.volumeIsEjectable ?? false) { kind = .internalDisk }
            else { kind = .external }
            let remount = rv?.volumeURLForRemounting
            var id: String
            if isRoot { id = "system" }
            else if !local, let r = remount { id = "net:" + ((r.host ?? "") + r.path).lowercased() }
            else if let u = rv?.volumeUUIDString { id = "uuid:" + u }
            else { id = "name:\(name):\(cap)" }
            var remountStr: String? = nil
            if let r = remount, var comps = URLComponents(url: r, resolvingAgainstBaseURL: false) {
                comps.password = nil
                remountStr = comps.url?.absoluteString
            }
            out.append(MountInfo(id: id, name: name, path: path, kind: kind, remountURL: remountStr))
        }
        return out
    }

    private func shouldAutoIndex(_ m: MountInfo) -> Bool {
        switch m.kind {
        case .system: return true
        case .network: return Settings.autoIndexNewVolumes && Settings.indexNetworkVolumes
        case .internalDisk: return Settings.autoIndexNewVolumes
        case .external: return Settings.autoIndexNewVolumes && Settings.indexRemovable
        }
    }

    func refreshMounts(initial: Bool) {
        let mounts = currentMounts()
        let ids = Set(mounts.map { $0.id })
        // went offline
        for v in volumes where v.isOnline && !ids.contains(v.id) {
            v.scan?.cancel()
            stopStream(v)
            indexLock.write {
                v.mountPath = nil
                v.lastSeen = Date()
            }
            if v.dirty, v.hasIndex { try? v.index.save(to: v.fileURL); v.dirty = false }
        }
        // online / new
        for m in mounts {
            if let v = volume(m.id) {
                let wasOffline = !v.isOnline
                indexLock.write {
                    v.name = m.name
                    v.mountPath = m.path
                    v.lastMountPath = m.path
                    v.lastSeen = Date()
                    v.kind = m.kind
                    if let r = m.remountURL { v.remountURL = r }
                }
                if v.enabled && (wasOffline || initial) { startVolume(v, initial: initial) }
            } else {
                let v = Volume(id: m.id, name: m.name, kind: m.kind, mountPath: m.path, enabled: shouldAutoIndex(m))
                v.remountURL = m.remountURL
                indexLock.write { volumes.append(v) }
                if v.enabled { startVolume(v, initial: initial) }
            }
        }
        indexLock.write {
            volumes.sort { a, b in
                if a.kind == .system { return b.kind != .system }
                if b.kind == .system { return false }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        saveMetas()
        notifyVolumesChanged()
        notifyIndexChanged()
    }

    private func startVolume(_ v: Volume, initial: Bool) {
        switch v.kind {
        case .system:
            if v.hasIndex && v.lastEventId > 0 {
                startStream(v, since: v.lastEventId)
            } else {
                fullScan(v)
            }
        case .network:
            let stale = v.lastScan.map { Date().timeIntervalSince($0) > Double(Settings.networkRescanMinutes * 60) } ?? true
            if !v.hasIndex || stale || !initial { fullScan(v) }
        case .internalDisk, .external:
            fullScan(v)
        }
    }

    private func scanOptions(for v: Volume) -> ScanOptions {
        var o = ScanOptions()
        o.excludeNames = Settings.excludeNames
        let user = Settings.excludePaths
        if v.kind == .system {
            o.excludePaths = VolumeManager.systemExcludes + user
        } else {
            o.excludePaths = user
            o.skipTopLevel = VolumeManager.skipTopLevel
        }
        return o
    }

    private func fullScan(_ v: Volume) {
        guard v.scan == nil, let path = v.mountPath else { return }
        let state = ScanState()
        indexLock.write { v.scan = state }
        stopStream(v)
        let startEvent = FSEventsGetCurrentEventId()
        let opts = scanOptions(for: v)
        notifyVolumesChanged()
        scanQueue.addOperation { [weak self] in
            var lastNotify = Date()
            let newIdx = VolumeIndex.scan(path: path, rootName: [], rootFlags: VolumeIndex.fDir | VolumeIndex.fRoot, opts: opts,
                                          progress: { n in
                                              state.progress = n
                                              if Date().timeIntervalSince(lastNotify) > 0.5 {
                                                  lastNotify = Date()
                                                  self?.notifyVolumesChanged()
                                              }
                                          },
                                          cancelled: { state.cancelled })
            self?.indexQueue.async {
                guard let self = self else { return }
                if state.cancelled {
                    indexLock.write { v.scan = nil }
                    self.notifyVolumesChanged()
                    return
                }
                indexLock.write {
                    v.index = newIdx
                    v.hasIndex = true
                    v.scan = nil
                    v.lastScan = Date()
                    v.dirty = true
                    if v.kind != .network { v.lastEventId = startEvent }
                }
                if v.kind != .network && v.isOnline { self.startStream(v, since: startEvent) }
                self.notifyIndexChanged()
                self.notifyVolumesChanged()
                do { try v.index.save(to: v.fileURL); v.dirty = false } catch { NSLog("Aninda save: \(error)") }
                self.saveMetas()
            }
        }
    }

    private func checkNetworkRescans() {
        for v in volumes where v.kind == .network && v.isOnline && v.enabled && v.scan == nil {
            let stale = v.lastScan.map { Date().timeIntervalSince($0) > Double(Settings.networkRescanMinutes * 60) } ?? true
            if stale { fullScan(v) }
        }
    }

    // MARK: - FSEvents

    private func startStream(_ v: Volume, since: UInt64) {
        stopStream(v)
        guard let path = v.mountPath else { return }
        let box = StreamBox(v.id)
        boxes[v.id] = box
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        let sinceId: FSEventStreamEventId = since == 0 ? FSEventStreamEventId(kFSEventStreamEventIdSinceNow) : since
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, fsCallback, &ctx, [path] as CFArray, sinceId, 1.0, flags) else { return }
        FSEventStreamSetDispatchQueue(s, indexQueue)
        FSEventStreamStart(s)
        v.stream = s
    }

    private func stopStream(_ v: Volume) {
        if let s = v.stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            v.stream = nil
        }
    }

    func handleEvents(volumeId: String, paths: [String], flags: [UInt32], ids: [UInt64]) {
        guard let v = volume(volumeId), let mp = v.mountPath, v.enabled else { return }
        let mustMask = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        var needFull = false
        for i in 0..<paths.count {
            let f = flags[i]
            if ids[i] > v.lastEventId { v.lastEventId = ids[i] }
            if f & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
            if f & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0 { needFull = true; continue }
            if f & UInt32(kFSEventStreamEventFlagRootChanged) != 0 {
                indexQueue.asyncAfter(deadline: .now() + 1) { self.refreshMounts(initial: false) }
                continue
            }
            var p = paths[i]
            if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            var rel: String
            if v.kind == .system {
                if p == "/System/Volumes/Data" { p = "/" }
                else if p.hasPrefix("/System/Volumes/Data/") { p = String(p.dropFirst("/System/Volumes/Data".count)) }
                if VolumeManager.systemExcludes.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { continue }
                rel = p == "/" ? "" : p
            } else {
                if p == mp { rel = "" }
                else if p.hasPrefix(mp + "/") { rel = String(p.dropFirst(mp.count)) }
                else { continue }
            }
            if Settings.excludePaths.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { continue }
            let must = f & mustMask != 0
            v.pending[rel] = (v.pending[rel] ?? false) || must
        }
        if needFull { v.pending = [:]; fullScan(v); return }
        if !v.pending.isEmpty && v.scan == nil { processPending(v) }
    }

    private struct Plan {
        var deletes = [Int32]()
        var updates = [(Int32, Int64, Int64)]()
        var files = [(Int32, [UInt8], Int64, Int64, UInt8)]()   // parent, name, size, mtime, flags
        var subtrees = [(Int32, VolumeIndex)]()
    }

    private func isExcluded(fullPath: String, name: String, parentIsRoot: Bool, v: Volume) -> Bool {
        if v.kind == .system {
            if VolumeManager.systemExcludes.contains(fullPath) { return true }
        } else if parentIsRoot && VolumeManager.skipTopLevel.contains(name) {
            return true
        }
        if Settings.excludePaths.contains(fullPath) { return true }
        for pat in Settings.excludeNames where !pat.isEmpty && fnmatch(pat, name, 0) == 0 { return true }
        return false
    }

    private func fullPath(_ v: Volume, _ i: Int32) -> String {
        let rel = v.index.relPath(Int(i))
        if rel.isEmpty { return v.mountPath ?? "/" }
        return v.prefix + rel
    }

    private func processPending(_ v: Volume) {
        let items = v.pending
        v.pending = [:]
        let idx = v.index
        idx.ensureChildren()
        var plan = Plan()
        var reconcile = Set<Int32>()
        var deleted = Set<Int32>()
        let opts = scanOptions(for: v)

        func nearestAncestor(_ rel: String) -> Int32 {
            var r = (rel as NSString).deletingLastPathComponent
            while true {
                if r.isEmpty || r == "/" { return 0 }
                if let x = idx.lookup(rel: r), idx.isDir(Int(x)), !idx.isDeleted(Int(x)) { return x }
                r = (r as NSString).deletingLastPathComponent
            }
        }

        for (rel, must) in items {
            let target = rel.isEmpty ? Int32(0) : idx.lookup(rel: rel)
            if let t = target, !idx.isDeleted(Int(t)) {
                if must && idx.isDir(Int(t)) {
                    if t == 0 { fullScan(v); return }
                    plan.deletes.append(t); deleted.insert(t)
                    reconcile.insert(nearestAncestor(rel))
                    continue
                }
                let fp = fullPath(v, t)
                var st = stat()
                if lstat(fp, &st) != 0 {
                    if t == 0 { continue }
                    plan.deletes.append(t); deleted.insert(t)
                    continue
                }
                let nowDir = (st.st_mode & S_IFMT) == S_IFDIR
                if nowDir != idx.isDir(Int(t)) {
                    plan.deletes.append(t); deleted.insert(t)
                    reconcile.insert(nearestAncestor(rel))
                    continue
                }
                plan.updates.append((t, nowDir ? 0 : Int64(st.st_size), mtimeOf(st)))
                if nowDir { reconcile.insert(t) }
            } else {
                reconcile.insert(nearestAncestor(rel))
            }
        }

        for d in reconcile where !deleted.contains(d) && !idx.isDeleted(Int(d)) {
            let dirPath = fullPath(v, d)
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { continue }
            var existing = [String: Int32]()
            for c in idx.children?[d] ?? [] where !idx.isDeleted(Int(c)) { existing[idx.name(Int(c))] = c }
            for name in contents {
                let childPath = dirPath == "/" ? "/" + name : dirPath + "/" + name
                if isExcluded(fullPath: childPath, name: name, parentIsRoot: d == 0, v: v) { continue }
                var st = stat()
                if lstat(childPath, &st) != 0 { continue }
                let isDirNow = (st.st_mode & S_IFMT) == S_IFDIR
                var hidden: UInt8 = 0
                if st.st_flags & UInt32(UF_HIDDEN) != 0 { hidden = VolumeIndex.fHidden }
                if let c = existing.removeValue(forKey: name) {
                    if isDirNow != idx.isDir(Int(c)) {
                        plan.deletes.append(c)
                    } else {
                        let sz: Int64 = isDirNow ? 0 : Int64(st.st_size)
                        let mt = mtimeOf(st)
                        if idx.size[Int(c)] != sz || idx.mtime[Int(c)] != mt { plan.updates.append((c, sz, mt)) }
                        continue
                    }
                }
                if isDirNow {
                    let sub = VolumeIndex.scan(path: childPath, rootName: Array(name.utf8), rootFlags: VolumeIndex.fDir | VolumeIndex.fRoot | hidden, opts: opts)
                    sub.mtime[0] = mtimeOf(st)
                    plan.subtrees.append((d, sub))
                } else {
                    plan.files.append((d, Array(name.utf8), Int64(st.st_size), mtimeOf(st), hidden))
                }
            }
            for (_, c) in existing { plan.deletes.append(c) }
        }

        if plan.deletes.isEmpty && plan.updates.isEmpty && plan.files.isEmpty && plan.subtrees.isEmpty { return }

        indexLock.write {
            for d in plan.deletes { idx.markDeleted(d) }
            for (i, s, m) in plan.updates where !idx.isDeleted(Int(i)) {
                idx.size[Int(i)] = s
                idx.mtime[Int(i)] = m
            }
            var added = [Int32]()
            for (p, n, s, m, f) in plan.files where !idx.isDeleted(Int(p)) {
                added.append(idx.appendEntry(name: n, parent: p, size: s, mtime: m, flags: f))
            }
            for (p, sub) in plan.subtrees where !idx.isDeleted(Int(p)) {
                added.append(contentsOf: idx.graft(sub, under: p))
            }
            idx.finalizeBatch(added: added, hadDeletions: !plan.deletes.isEmpty)
            v.dirty = true
        }
        notifyIndexChanged()
    }

    // MARK: - Notifications

    func notifyIndexChanged() {
        DispatchQueue.main.async {
            if self.notifyScheduled { return }
            self.notifyScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.notifyScheduled = false
                NotificationCenter.default.post(name: .indexChanged, object: nil)
            }
        }
    }

    func notifyVolumesChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .volumesChanged, object: nil)
        }
    }
}
