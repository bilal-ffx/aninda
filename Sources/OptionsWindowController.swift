import AppKit

final class OptionsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let tabs = NSTabView()
    private let disksTable = NSTableView()
    private let sharesTable = NSTableView()
    private let excludeTable = NSTableView()
    private var vols = [VolumeSnapshot]()
    private var shares = [String]()
    private var excludes = [String]()
    private let namesField = NSTextField(string: "")
    private var observers = [NSObjectProtocol]()
    private var refreshTimer: Timer?

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 470),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 620, height: 420)
        super.init(window: w)
        w.delegate = self
        build()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .volumesChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadVolumes() })
        observers.append(nc.addObserver(forName: .indexChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadVolumes() })
        observers.append(nc.addObserver(forName: .languageChanged, object: nil, queue: .main) { [weak self] _ in self?.build() })
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    func windowDidBecomeKey(_ notification: Notification) {
        reloadVolumes()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            if self?.vols.contains(where: { $0.scanning }) == true { self?.reloadVolumes() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        saveNames()
    }

    // MARK: - Build

    private func build() {
        guard let w = window else { return }
        w.title = L.s("opt.title")
        let selected = tabs.selectedTabViewItem.map { tabs.indexOfTabViewItem($0) } ?? 0
        for item in tabs.tabViewItems { tabs.removeTabViewItem(item) }
        tabs.addTabViewItem(tab(L.s("opt.general"), generalView()))
        tabs.addTabViewItem(tab(L.s("opt.disks"), disksView()))
        tabs.addTabViewItem(tab(L.s("opt.network"), networkView()))
        tabs.addTabViewItem(tab(L.s("opt.exclude"), excludeView()))
        if selected < tabs.numberOfTabViewItems { tabs.selectTabViewItem(at: selected) }
        let content = NSView()
        tabs.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        w.contentView = content
        reloadVolumes()
    }

    private func tab(_ title: String, _ view: NSView) -> NSTabViewItem {
        let t = NSTabViewItem()
        t.label = title
        let holder = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: holder.topAnchor, constant: 14),
            view.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
            view.bottomAnchor.constraint(lessThanOrEqualTo: holder.bottomAnchor, constant: -14),
        ])
        t.view = holder
        return t
    }

    private func vstack(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        return s
    }

    private func check(_ key: String, _ value: Bool, _ sel: Selector) -> NSButton {
        let b = NSButton(checkboxWithTitle: L.s(key), target: self, action: sel)
        b.state = value ? .on : .off
        return b
    }

    private func button(_ key: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: L.s(key), target: self, action: sel)
        b.bezelStyle = .rounded
        return b
    }

    private func wrapLabel(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.textColor = .secondaryLabelColor
        l.font = NSFont.systemFont(ofSize: 11)
        l.preferredMaxLayoutWidth = 620
        return l
    }

    private func generalView() -> NSView {
        let langPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        langPopup.addItems(withTitles: ["Türkçe", "English"])
        langPopup.selectItem(at: L.lang == .tr ? 0 : 1)
        langPopup.target = self
        langPopup.action = #selector(languageChanged(_:))
        let langRow = NSStackView(views: [NSTextField(labelWithString: L.s("opt.language")), langPopup])
        langRow.orientation = .horizontal
        return vstack([
            langRow,
            check("opt.hotkey", Settings.hotkeyEnabled, #selector(toggleHotkey(_:))),
            check("opt.statusItem", Settings.statusItemEnabled, #selector(toggleStatusItem(_:))),
            check("menu.showHidden", Settings.showHidden, #selector(toggleHidden(_:))),
            check("menu.filterBar", Settings.showFilterBar, #selector(toggleFilterBar(_:))),
        ], spacing: 14)
    }

    private func makeTable(_ t: NSTableView, columns: [(String, String, CGFloat)]) -> NSScrollView {
        for c in t.tableColumns { t.removeTableColumn(c) }
        for (id, key, w) in columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = key.isEmpty ? "" : L.s(key)
            c.width = w
            t.addTableColumn(c)
        }
        t.dataSource = self
        t.delegate = self
        t.rowHeight = 22
        t.usesAlternatingRowBackgroundColors = true
        t.allowsMultipleSelection = false
        t.headerView = columns.count > 1 ? NSTableHeaderView() : nil
        let s = NSScrollView()
        s.documentView = t
        s.hasVerticalScroller = true
        s.borderType = .bezelBorder
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func disksView() -> NSView {
        let scroll = makeTable(disksTable, columns: [("enabled", "opt.col.index", 50), ("name", "col.disk", 170), ("kind", "opt.col.kind", 100),
                                                     ("status", "opt.col.status", 120), ("count", "opt.col.count", 90), ("lastScan", "opt.col.lastScan", 120)])
        scroll.heightAnchor.constraint(equalToConstant: 170).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 640).isActive = true
        let buttons = NSStackView(views: [button("opt.scanNow", #selector(scanSelected(_:))),
                                          button("opt.forget", #selector(forgetSelected(_:))),
                                          button("opt.scanAll", #selector(scanAll(_:)))])
        buttons.orientation = .horizontal
        let intervals = [15, 30, 60, 180, 360, 1440]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for m in intervals {
            popup.addItem(withTitle: L.minutes(m))
            popup.lastItem?.tag = m
        }
        if !popup.selectItem(withTag: Settings.networkRescanMinutes) { popup.selectItem(withTag: 60) }
        popup.target = self
        popup.action = #selector(intervalChanged(_:))
        let row = NSStackView(views: [NSTextField(labelWithString: L.s("opt.rescanEvery")), popup])
        row.orientation = .horizontal
        return vstack([
            scroll, buttons,
            check("opt.autoIndex", Settings.autoIndexNewVolumes, #selector(toggleAuto(_:))),
            check("opt.removable", Settings.indexRemovable, #selector(toggleRemovable(_:))),
            check("opt.networkIndex", Settings.indexNetworkVolumes, #selector(toggleNetwork(_:))),
            row,
        ])
    }

    private func networkView() -> NSView {
        shares = Settings.networkShares
        let scroll = makeTable(sharesTable, columns: [("share", "", 600)])
        scroll.heightAnchor.constraint(equalToConstant: 170).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 640).isActive = true
        let buttons = NSStackView(views: [button("opt.add", #selector(addShare(_:))),
                                          button("opt.remove", #selector(removeShare(_:))),
                                          button("opt.connectNow", #selector(connectShares(_:)))])
        buttons.orientation = .horizontal
        return vstack([wrapLabel(L.s("opt.shares.info")), scroll, buttons])
    }

    private func excludeView() -> NSView {
        excludes = Settings.excludePaths
        let scroll = makeTable(excludeTable, columns: [("path", "", 600)])
        scroll.heightAnchor.constraint(equalToConstant: 140).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 640).isActive = true
        let buttons = NSStackView(views: [button("opt.add", #selector(addExclude(_:))),
                                          button("opt.remove", #selector(removeExclude(_:)))])
        buttons.orientation = .horizontal
        namesField.stringValue = Settings.excludeNames.joined(separator: ", ")
        namesField.placeholderString = "node_modules, *.tmp, .git"
        namesField.widthAnchor.constraint(equalToConstant: 640).isActive = true
        namesField.target = self
        namesField.action = #selector(namesChanged(_:))
        return vstack([
            NSTextField(labelWithString: L.s("opt.exclude.folders")), scroll, buttons,
            NSTextField(labelWithString: L.s("opt.exclude.names")), namesField,
            wrapLabel(L.s("opt.exclude.note")),
            button("opt.reindexNow", #selector(scanAll(_:))),
        ])
    }

    // MARK: - Data

    private func reloadVolumes() {
        vols = VolumeManager.shared.snapshots()
        let sel = disksTable.selectedRow
        disksTable.reloadData()
        if sel >= 0 && sel < vols.count { disksTable.selectRowIndexes(IndexSet(integer: sel), byExtendingSelection: false) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === disksTable { return vols.count }
        if tableView === sharesTable { return shares.count }
        return excludes.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue else { return nil }
        if tableView === disksTable {
            guard row < vols.count else { return nil }
            let v = vols[row]
            if id == "enabled" {
                let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleVolume(_:)))
                b.state = v.enabled ? .on : .off
                b.tag = row
                return b
            }
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail
            switch id {
            case "name": tf.stringValue = v.name
            case "kind":
                switch v.kind {
                case .system: tf.stringValue = L.s("kind.system")
                case .internalDisk: tf.stringValue = L.s("kind.internal")
                case .external: tf.stringValue = L.s("kind.external")
                case .network: tf.stringValue = L.s("kind.network")
                }
            case "status":
                if v.scanning { tf.stringValue = L.f("state.scanning", Fmt.number(v.progress)) }
                else { tf.stringValue = v.online ? L.s("state.online") : L.s("state.offline") }
                tf.textColor = v.online ? .labelColor : .secondaryLabelColor
            case "count": tf.stringValue = v.hasIndex ? Fmt.number(v.count) : "—"
            case "lastScan": tf.stringValue = Fmt.dateLong(v.lastScan)
            default: break
            }
            return tf
        }
        let tf = NSTextField(labelWithString: tableView === sharesTable ? shares[row] : excludes[row])
        tf.lineBreakMode = .byTruncatingMiddle
        return tf
    }

    private func selectedVolume() -> VolumeSnapshot? {
        let r = disksTable.selectedRow
        return r >= 0 && r < vols.count ? vols[r] : nil
    }

    // MARK: - Actions

    private func changed() { NotificationCenter.default.post(name: .settingsChanged, object: nil) }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        L.lang = sender.indexOfSelectedItem == 0 ? .tr : .en
    }
    @objc private func toggleHotkey(_ b: NSButton) { Settings.hotkeyEnabled = b.state == .on; changed() }
    @objc private func toggleStatusItem(_ b: NSButton) { Settings.statusItemEnabled = b.state == .on; changed() }
    @objc private func toggleHidden(_ b: NSButton) { Settings.showHidden = b.state == .on; changed() }
    @objc private func toggleFilterBar(_ b: NSButton) { Settings.showFilterBar = b.state == .on; changed() }
    @objc private func toggleAuto(_ b: NSButton) { Settings.autoIndexNewVolumes = b.state == .on }
    @objc private func toggleRemovable(_ b: NSButton) { Settings.indexRemovable = b.state == .on }
    @objc private func toggleNetwork(_ b: NSButton) { Settings.indexNetworkVolumes = b.state == .on }
    @objc private func intervalChanged(_ p: NSPopUpButton) { Settings.networkRescanMinutes = p.selectedTag() }

    @objc private func toggleVolume(_ b: NSButton) {
        guard b.tag < vols.count else { return }
        VolumeManager.shared.setEnabled(id: vols[b.tag].id, b.state == .on)
    }

    @objc private func scanSelected(_ s: Any?) {
        if let v = selectedVolume() { VolumeManager.shared.rescan(id: v.id) }
    }

    @objc private func scanAll(_ s: Any?) {
        saveNames()
        VolumeManager.shared.rescanAll()
    }

    @objc private func forgetSelected(_ s: Any?) {
        guard let v = selectedVolume() else { return }
        let a = NSAlert()
        a.messageText = L.f("forget.confirm", v.name)
        a.addButton(withTitle: L.s("opt.forget"))
        a.addButton(withTitle: L.s("cancel"))
        if a.runModal() == .alertFirstButtonReturn { VolumeManager.shared.forget(id: v.id) }
    }

    @objc private func addShare(_ s: Any?) {
        let a = NSAlert()
        a.messageText = L.s("share.prompt")
        a.addButton(withTitle: L.s("opt.add"))
        a.addButton(withTitle: L.s("cancel"))
        let f = NSTextField(string: "smb://")
        f.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let url = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard url.contains("://"), !shares.contains(url) else { return }
        shares.append(url)
        Settings.networkShares = shares
        sharesTable.reloadData()
        VolumeManager.shared.mountShare(url, allowUI: true)
    }

    @objc private func removeShare(_ s: Any?) {
        let r = sharesTable.selectedRow
        guard r >= 0 && r < shares.count else { return }
        shares.remove(at: r)
        Settings.networkShares = shares
        sharesTable.reloadData()
    }

    @objc private func connectShares(_ s: Any?) {
        let r = sharesTable.selectedRow
        if r >= 0 && r < shares.count { VolumeManager.shared.mountShare(shares[r], allowUI: true) }
        else { VolumeManager.shared.mountSavedShares(allowUI: true) }
    }

    @objc private func addExclude(_ s: Any?) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for u in p.urls where !excludes.contains(u.path) { excludes.append(u.path) }
        Settings.excludePaths = excludes
        excludeTable.reloadData()
    }

    @objc private func removeExclude(_ s: Any?) {
        let r = excludeTable.selectedRow
        guard r >= 0 && r < excludes.count else { return }
        excludes.remove(at: r)
        Settings.excludePaths = excludes
        excludeTable.reloadData()
    }

    @objc private func namesChanged(_ s: Any?) { saveNames() }

    private func saveNames() {
        let names = namesField.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Settings.excludeNames = names
    }
}
