import AppKit
import Quartz
import UniformTypeIdentifiers

// MARK: - Table subclass

final class ResultsTableView: NSTableView {
    weak var controller: MainWindowController?
    var isOfflineTable = false

    override func keyDown(with event: NSEvent) {
        guard let c = controller else { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76: // return / enter
            if flags.contains(.command) { c.revealSelected(self) } else { c.openSelected(self) }
            return
        case 49: // space
            c.toggleQuickLook(self)
            return
        case 51, 117: // delete / forward delete
            if flags.contains(.command) { c.trashSelected(self); return }
        case 126: // up arrow
            if selectedRow <= 0 && !isOfflineTable && flags.isDisjoint(with: [.shift, .command]) { c.focusSearch(self); return }
        default:
            break
        }
        if flags.isDisjoint(with: [.command, .control, .option]),
           let chars = event.characters, let first = chars.unicodeScalars.first,
           first.value >= 33, first.value != 127, !(first.value >= 0xF700 && first.value <= 0xF8FF) {
            c.typeIntoSearch(chars)
            return
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) { controller?.copyFiles(self) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let r = row(at: p)
        if r >= 0 && !selectedRowIndexes.contains(r) {
            selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        }
        window?.makeFirstResponder(self)
        return controller?.contextMenu(for: self)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
        panel.delegate = controller
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

/// Header strip of the offline section; dragging it resizes the section.
final class DragHeaderView: NSView {
    var onDrag: ((CGFloat) -> Void)?
    private var lastY: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.blended(withFraction: 0.04, of: .black)?.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
    override func resetCursorRects() {
        addCursorRect(NSRect(x: 0, y: bounds.height - 5, width: bounds.width, height: 5), cursor: .resizeUpDown)
    }
    override func mouseDown(with event: NSEvent) { lastY = event.locationInWindow.y }
    override func mouseDragged(with event: NSEvent) {
        let y = event.locationInWindow.y
        onDrag?(y - lastY)
        lastY = y
    }
}

final class StatusBarView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

// MARK: - Controller

final class MainWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate,
    NSSearchFieldDelegate, NSMenuItemValidation, QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    static let typeDefs: [(key: String, filter: String)] = [
        ("type.all", ""),
        ("type.audio", "ext:mp3;wav;aac;flac;m4a;ogg;wma;aif;aiff;alac;opus;mid;midi;caf"),
        ("type.compressed", "ext:zip;rar;7z;tar;gz;tgz;bz2;xz;dmg;iso;cab;lz;zst;sit"),
        ("type.document", "ext:pdf;doc;docx;xls;xlsx;ppt;pptx;txt;rtf;md;csv;pages;numbers;key;odt;ods;odp;epub;html;htm;json;xml"),
        ("type.executable", "ext:app;command;sh;pkg;mpkg;exe;bat;msi;jar;tool;workflow"),
        ("type.folder", "folder:"),
        ("type.picture", "ext:jpg;jpeg;png;gif;bmp;tif;tiff;heic;heif;webp;psd;ai;svg;raw;cr2;cr3;nef;arw;dng;orf;rw2;ico;icns;avif"),
        ("type.video", "ext:mp4;mov;m4v;avi;mkv;wmv;flv;webm;mxf;mts;m2ts;3gp;mpg;mpeg;braw;r3d;vob"),
    ]
    static let dateDefs: [(key: String, filter: String)] = [
        ("date.any", ""), ("date.today", "dm:today"), ("date.yesterday", "dm:yesterday"),
        ("date.thisweek", "dm:thisweek"), ("date.thismonth", "dm:thismonth"), ("date.thisyear", "dm:thisyear"),
        ("date.last7", "dm:last7days"), ("date.last30", "dm:last30days"), ("date.last365", "dm:last365days"),
        ("date.custom", ""),
    ]
    static let sizeDefs: [(key: String, filter: String)] = [
        ("size.any", ""), ("size.empty", "size:empty"), ("size.tiny", "size:tiny"), ("size.small", "size:small"),
        ("size.medium", "size:medium"), ("size.large", "size:large"), ("size.huge", "size:huge"),
        ("size.gigantic", "size:gigantic"), ("size.gb", "size:>1gb"), ("size.custom", ""),
    ]

    enum Location: Equatable { case all, online, offline, disk(String), folder(String) }

    let searchField = NSSearchField()
    let typePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let datePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let sizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let locPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let typeLabel = NSTextField(labelWithString: "")
    let dateLabel = NSTextField(labelWithString: "")
    let sizeLabel = NSTextField(labelWithString: "")
    let locLabel = NSTextField(labelWithString: "")
    let clearButton = NSButton(title: "", target: nil, action: nil)
    var filterBar: NSStackView!
    let table = ResultsTableView()
    let offlineTable = ResultsTableView()
    let mainScroll = NSScrollView()
    let offlineScroll = NSScrollView()
    let offlineContainer = NSView()
    let offlineHeader = DragHeaderView()
    let disclosure = NSButton()
    let offlineTitle = NSButton(title: "", target: nil, action: nil)
    let statusBar = StatusBarView()
    let statusLeft = NSTextField(labelWithString: "")
    let statusRight = NSTextField(labelWithString: "")
    var offlineHeightConstraint: NSLayoutConstraint!

    var online = ResultSet.empty
    var offline = ResultSet.empty
    var totalIndexed = 0
    var lastError: String? = nil
    var sortKey: SortKey = .name
    var ascending = true
    var typeIndex = 0
    var dateIndex = 0
    var sizeIndex = 0
    var customDate = ""
    var customSize = ""
    var location: Location = .all
    var locationDiskNames = [String]()
    private var lastDateIndex = 0
    private var lastSizeIndex = 0

    private var currentToken: ScanState? = nil
    private var searchGen = 0
    private static let searchQueue = DispatchQueue(label: "aninda.search", qos: .userInitiated)
    private var offlineExpandedHeight: CGFloat = CGFloat(max(120, UserDefaults.standard.double(forKey: "offlineHeight") == 0 ? 190 : UserDefaults.standard.double(forKey: "offlineHeight")))
    private let headerHeight: CGFloat = 26
    private var syncingSort = false
    private var iconCache = [String: NSImage]()
    private var observers = [NSObjectProtocol]()

    var onClose: ((MainWindowController) -> Void)?

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.minSize = NSSize(width: 560, height: 340)
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        super.init(window: w)
        w.delegate = self
        buildUI()
        applyLanguage()
        applySettingsVisibility()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .indexChanged, object: nil, queue: .main) { [weak self] _ in self?.runSearch(preserve: true) })
        observers.append(nc.addObserver(forName: .volumesChanged, object: nil, queue: .main) { [weak self] _ in self?.volumesChanged() })
        observers.append(nc.addObserver(forName: .languageChanged, object: nil, queue: .main) { [weak self] _ in self?.applyLanguage() })
        observers.append(nc.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applySettingsVisibility()
            self?.runSearch(preserve: true)
        })
        runSearch(preserve: false)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let w = window else { return }
        let content = NSView()
        w.contentView = content

        // Search row
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldAction(_:))
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.font = NSFont.systemFont(ofSize: 14)
        searchField.focusRingType = .none
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.heightAnchor.constraint(equalToConstant: 26).isActive = true

        typePopup.target = self
        typePopup.action = #selector(typeChanged(_:))
        typePopup.setContentHuggingPriority(.required, for: .horizontal)

        let top = NSStackView(views: [searchField, typePopup])
        top.orientation = .horizontal
        top.spacing = 6
        top.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)

        // Filter bar
        for (p, sel) in [(datePopup, #selector(dateChanged(_:))), (sizePopup, #selector(sizeChanged(_:))), (locPopup, #selector(locationChanged(_:)))] {
            p.target = self
            p.action = sel
            p.controlSize = .small
            p.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        for l in [dateLabel, sizeLabel, locLabel, typeLabel] {
            l.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            l.textColor = .secondaryLabelColor
        }
        clearButton.target = self
        clearButton.action = #selector(clearFilters(_:))
        clearButton.bezelStyle = .recessed
        clearButton.controlSize = .small
        clearButton.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        filterBar = NSStackView(views: [dateLabel, datePopup, sizeLabel, sizePopup, locLabel, locPopup, spacer, clearButton])
        filterBar.orientation = .horizontal
        filterBar.spacing = 6
        filterBar.setCustomSpacing(16, after: datePopup)
        filterBar.setCustomSpacing(16, after: sizePopup)
        filterBar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 6, right: 8)

        // Tables
        configure(table, offline: false)
        configure(offlineTable, offline: true)
        for (s, t) in [(mainScroll, table), (offlineScroll, offlineTable)] {
            s.documentView = t
            s.hasVerticalScroller = true
            s.hasHorizontalScroller = true
            s.autohidesScrollers = true
            s.borderType = .noBorder
            s.translatesAutoresizingMaskIntoConstraints = false
        }

        // Offline section
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.target = self
        disclosure.action = #selector(toggleOfflinePanel(_:))
        disclosure.translatesAutoresizingMaskIntoConstraints = false
        offlineTitle.isBordered = false
        offlineTitle.alignment = .left
        offlineTitle.target = self
        offlineTitle.action = #selector(toggleOfflinePanel(_:))
        offlineTitle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        offlineTitle.translatesAutoresizingMaskIntoConstraints = false
        offlineTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let offIcon = NSImageView()
        offIcon.image = NSImage(systemSymbolName: "externaldrive.badge.xmark", accessibilityDescription: nil)
        offIcon.contentTintColor = .secondaryLabelColor
        offIcon.translatesAutoresizingMaskIntoConstraints = false
        offlineHeader.translatesAutoresizingMaskIntoConstraints = false
        offlineHeader.addSubview(disclosure)
        offlineHeader.addSubview(offIcon)
        offlineHeader.addSubview(offlineTitle)
        offlineHeader.onDrag = { [weak self] dy in self?.dragOffline(dy) }
        NSLayoutConstraint.activate([
            disclosure.leadingAnchor.constraint(equalTo: offlineHeader.leadingAnchor, constant: 6),
            disclosure.centerYAnchor.constraint(equalTo: offlineHeader.centerYAnchor),
            offIcon.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor, constant: 2),
            offIcon.centerYAnchor.constraint(equalTo: offlineHeader.centerYAnchor),
            offIcon.widthAnchor.constraint(equalToConstant: 18),
            offlineTitle.leadingAnchor.constraint(equalTo: offIcon.trailingAnchor, constant: 6),
            offlineTitle.trailingAnchor.constraint(lessThanOrEqualTo: offlineHeader.trailingAnchor, constant: -8),
            offlineTitle.centerYAnchor.constraint(equalTo: offlineHeader.centerYAnchor),
            offlineHeader.heightAnchor.constraint(equalToConstant: headerHeight),
        ])
        offlineContainer.translatesAutoresizingMaskIntoConstraints = false
        offlineContainer.addSubview(offlineHeader)
        offlineContainer.addSubview(offlineScroll)
        NSLayoutConstraint.activate([
            offlineHeader.topAnchor.constraint(equalTo: offlineContainer.topAnchor),
            offlineHeader.leadingAnchor.constraint(equalTo: offlineContainer.leadingAnchor),
            offlineHeader.trailingAnchor.constraint(equalTo: offlineContainer.trailingAnchor),
            offlineScroll.topAnchor.constraint(equalTo: offlineHeader.bottomAnchor),
            offlineScroll.leadingAnchor.constraint(equalTo: offlineContainer.leadingAnchor),
            offlineScroll.trailingAnchor.constraint(equalTo: offlineContainer.trailingAnchor),
            offlineScroll.bottomAnchor.constraint(equalTo: offlineContainer.bottomAnchor),
        ])
        offlineHeightConstraint = offlineContainer.heightAnchor.constraint(equalToConstant: headerHeight)
        offlineHeightConstraint.isActive = true

        // Status bar
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        for l in [statusLeft, statusRight] {
            l.font = NSFont.systemFont(ofSize: 11)
            l.translatesAutoresizingMaskIntoConstraints = false
            l.lineBreakMode = .byTruncatingTail
            statusBar.addSubview(l)
        }
        statusRight.textColor = .secondaryLabelColor
        statusRight.alignment = .right
        statusRight.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            statusBar.heightAnchor.constraint(equalToConstant: 22),
            statusLeft.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 8),
            statusLeft.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusRight.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -8),
            statusRight.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusRight.leadingAnchor.constraint(greaterThanOrEqualTo: statusLeft.trailingAnchor, constant: 16),
        ])

        // Main vertical stack
        let stack = NSStackView(views: [top, filterBar!, mainScroll, offlineContainer, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        for v in [top, filterBar!, mainScroll, offlineContainer, statusBar] as [NSView] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        mainScroll.setContentHuggingPriority(.init(1), for: .vertical)
        mainScroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        mainScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        w.initialFirstResponder = searchField
    }

    private func configure(_ t: ResultsTableView, offline: Bool) {
        t.controller = self
        t.isOfflineTable = offline
        if #available(macOS 11.0, *) { t.style = .plain }
        t.usesAlternatingRowBackgroundColors = false
        t.rowHeight = 20
        t.intercellSpacing = NSSize(width: 4, height: 0)
        t.allowsMultipleSelection = true
        t.allowsColumnReordering = true
        t.allowsColumnResizing = true
        t.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        t.gridStyleMask = []
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.doubleAction = #selector(doubleClicked(_:))
        t.setDraggingSourceOperationMask(.copy, forLocal: false)
        func add(_ id: String, _ width: CGFloat) {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.width = width
            c.minWidth = 40
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            if id == "size" { c.headerCell.alignment = .right }
            t.addTableColumn(c)
        }
        add("name", 280)
        add("path", offline ? 300 : 380)
        if offline { add("disk", 120) }
        add("size", 90)
        add("date", 130)
        t.autosaveName = offline ? "AnindaOfflineColumns" : "AnindaColumns"
        t.autosaveTableColumns = true
        t.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 12)
        tf.lineBreakMode = id.rawValue == "path" ? .byTruncatingMiddle : .byTruncatingTail
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(tf)
        cell.textField = tf
        if id.rawValue == "name" {
            let iv = NSImageView()
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.imageScaling = .scaleProportionallyUpOrDown
            cell.addSubview(iv)
            cell.imageView = iv
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16),
                iv.heightAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 5),
            ])
        } else {
            tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        }
        if id.rawValue == "size" { tf.alignment = .right }
        NSLayoutConstraint.activate([
            tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: - Language / settings

    func applyLanguage() {
        searchField.placeholderString = L.s("search.placeholder")
        func fill(_ p: NSPopUpButton, _ defs: [(key: String, filter: String)], _ sel: Int) {
            p.removeAllItems()
            p.addItems(withTitles: defs.map { L.s($0.key) })
            p.selectItem(at: sel)
        }
        fill(typePopup, Self.typeDefs, typeIndex)
        fill(datePopup, Self.dateDefs, dateIndex)
        fill(sizePopup, Self.sizeDefs, sizeIndex)
        if !customDate.isEmpty, dateIndex == Self.dateDefs.count - 1 { datePopup.selectedItem?.title = customDateTitle() }
        if !customSize.isEmpty, sizeIndex == Self.sizeDefs.count - 1 { sizePopup.selectedItem?.title = customSize }
        rebuildLocationPopup()
        dateLabel.stringValue = L.s("filter.date")
        sizeLabel.stringValue = L.s("filter.size")
        locLabel.stringValue = L.s("filter.location")
        clearButton.title = L.s("filter.clear")
        for t in [table, offlineTable] as [NSTableView] {
            for c in t.tableColumns {
                c.title = L.s("col." + c.identifier.rawValue)
            }
            t.headerView?.needsDisplay = true
            t.reloadData()
        }
        updateOfflineHeader()
        updateStatus()
        updateTitle()
    }

    func applySettingsVisibility() {
        filterBar.isHidden = !Settings.showFilterBar
        statusBar.isHidden = !Settings.showStatusBar
        updateOfflineHeader()
    }

    private func volumesChanged() {
        rebuildLocationPopup()
        updateOfflineHeader()
        updateStatus()
    }

    // MARK: - Filters

    private func customDateTitle() -> String {
        customDate.replacingOccurrences(of: "dm:", with: "").replacingOccurrences(of: "..", with: " – ")
    }

    func filterString() -> String {
        var parts = [String]()
        parts.append(Self.typeDefs[typeIndex].filter)
        if dateIndex == Self.dateDefs.count - 1 { parts.append(customDate) } else { parts.append(Self.dateDefs[dateIndex].filter) }
        if sizeIndex == Self.sizeDefs.count - 1 { parts.append(customSize.isEmpty ? "" : "size:" + customSize.replacingOccurrences(of: " ", with: "")) }
        else { parts.append(Self.sizeDefs[sizeIndex].filter) }
        switch location {
        case .all: break
        case .online: parts.append("online:")
        case .offline: parts.append("offline:")
        case .disk(let n): parts.append("disk:\"=\(Fold.foldString(n))\"")
        case .folder(let p): parts.append("infolder:\"\(p)\"")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func rebuildLocationPopup() {
        let m = NSMenu()
        func item(_ title: String, _ tag: Int) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.tag = tag
            return i
        }
        m.addItem(item(L.s("loc.all"), 0))
        m.addItem(item(L.s("loc.onlineOnly"), 1))
        m.addItem(item(L.s("loc.offlineOnly"), 2))
        m.addItem(.separator())
        let vols = VolumeManager.shared.snapshots().filter { $0.enabled }
        locationDiskNames = vols.map { $0.name }
        for (k, v) in vols.enumerated() {
            let i = item(v.name, 100 + k)
            let sym = v.kind == .network ? "network" : (v.kind == .system ? "internaldrive" : "externaldrive")
            if let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil) {
                img.size = NSSize(width: 14, height: 14)
                i.image = img
            }
            if !v.online {
                i.attributedTitle = NSAttributedString(string: v.name + "  (" + L.s("state.offline") + ")",
                                                       attributes: [.foregroundColor: NSColor.secondaryLabelColor])
            }
            m.addItem(i)
        }
        m.addItem(.separator())
        if case .folder(let p) = location {
            m.addItem(item((p as NSString).abbreviatingWithTildeInPath, 901))
        }
        m.addItem(item(L.s("loc.folder"), 900))
        locPopup.menu = m
        var sel = 0
        switch location {
        case .all: sel = 0
        case .online: sel = 1
        case .offline: sel = 2
        case .disk(let n): sel = 100 + (locationDiskNames.firstIndex(of: n) ?? -100)
        case .folder: sel = 901
        }
        if !locPopup.selectItem(withTag: sel) { locPopup.selectItem(withTag: 0); location = .all }
    }

    @objc func typeChanged(_ sender: Any?) {
        typeIndex = max(0, typePopup.indexOfSelectedItem)
        runSearch(preserve: false)
    }

    func setType(_ i: Int) {
        typeIndex = max(0, min(Self.typeDefs.count - 1, i))
        typePopup.selectItem(at: typeIndex)
        runSearch(preserve: false)
    }

    @objc func dateChanged(_ sender: Any?) {
        let i = datePopup.indexOfSelectedItem
        if i == Self.dateDefs.count - 1 {
            if let s = askCustomDate() {
                customDate = s
                dateIndex = i
                datePopup.selectedItem?.title = customDateTitle()
            } else {
                datePopup.selectItem(at: lastDateIndex)
                return
            }
        } else {
            dateIndex = max(0, i)
            datePopup.lastItem?.title = L.s("date.custom")
        }
        lastDateIndex = dateIndex
        runSearch(preserve: false)
    }

    @objc func sizeChanged(_ sender: Any?) {
        let i = sizePopup.indexOfSelectedItem
        if i == Self.sizeDefs.count - 1 {
            if let s = askCustomSize() {
                customSize = s
                sizeIndex = i
                sizePopup.selectedItem?.title = s
            } else {
                sizePopup.selectItem(at: lastSizeIndex)
                return
            }
        } else {
            sizeIndex = max(0, i)
            sizePopup.lastItem?.title = L.s("size.custom")
        }
        lastSizeIndex = sizeIndex
        runSearch(preserve: false)
    }

    @objc func locationChanged(_ sender: Any?) {
        let tag = locPopup.selectedTag()
        switch tag {
        case 0: location = .all
        case 1: location = .online
        case 2: location = .offline
        case 900:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let url = panel.url {
                location = .folder(url.path)
            }
            rebuildLocationPopup()
        case 901: break
        default:
            let k = tag - 100
            if k >= 0 && k < locationDiskNames.count { location = .disk(locationDiskNames[k]) }
        }
        runSearch(preserve: false)
    }

    @objc func clearFilters(_ sender: Any?) {
        typeIndex = 0; dateIndex = 0; sizeIndex = 0; lastDateIndex = 0; lastSizeIndex = 0
        customDate = ""; customSize = ""
        location = .all
        applyLanguage()
        runSearch(preserve: false)
    }

    private func askCustomDate() -> String? {
        let a = NSAlert()
        a.messageText = L.s("date.custom").replacingOccurrences(of: "…", with: "")
        a.addButton(withTitle: L.s("ok"))
        a.addButton(withTitle: L.s("cancel"))
        let from = NSDatePicker(), to = NSDatePicker()
        for p in [from, to] {
            p.datePickerElements = .yearMonthDay
            p.datePickerStyle = .textFieldAndStepper
            p.locale = L.locale
        }
        from.dateValue = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
        to.dateValue = Date()
        let grid = NSGridView(views: [[NSTextField(labelWithString: L.s("from")), from],
                                      [NSTextField(labelWithString: L.s("to")), to]])
        grid.rowSpacing = 8
        grid.frame = NSRect(x: 0, y: 0, width: 280, height: 60)
        a.accessoryView = grid
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "dd.MM.yyyy"
        var f = from.dateValue, t = to.dateValue
        if f > t { swap(&f, &t) }
        return "dm:\(df.string(from: f))..\(df.string(from: t))"
    }

    private func askCustomSize() -> String? {
        let a = NSAlert()
        a.messageText = L.s("size.custom").replacingOccurrences(of: "…", with: "")
        a.addButton(withTitle: L.s("ok"))
        a.addButton(withTitle: L.s("cancel"))
        let minF = NSTextField(string: ""), maxF = NSTextField(string: "")
        minF.placeholderString = "100mb"
        maxF.placeholderString = "2gb"
        for f in [minF, maxF] { f.widthAnchor.constraint(equalToConstant: 140).isActive = true }
        let grid = NSGridView(views: [[NSTextField(labelWithString: L.s("min")), minF],
                                      [NSTextField(labelWithString: L.s("max")), maxF]])
        grid.rowSpacing = 8
        grid.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        a.accessoryView = grid
        a.window.initialFirstResponder = minF
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let lo = minF.stringValue.trimmingCharacters(in: .whitespaces)
        let hi = maxF.stringValue.trimmingCharacters(in: .whitespaces)
        if lo.isEmpty && hi.isEmpty { return nil }
        return "\(lo)..\(hi)"
    }

    // MARK: - Search

    @objc func searchFieldAction(_ sender: Any?) { runSearch(preserve: false) }

    func controlTextDidChange(_ obj: Notification) { runSearch(preserve: false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.moveDown(_:)) {
            if table.numberOfRows > 0 {
                window?.makeFirstResponder(table)
                if table.selectedRow < 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
                table.scrollRowToVisible(table.selectedRow)
            }
            return true
        }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            if table.selectedRow < 0 && table.numberOfRows > 0 {
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
            openSelected(table)
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            if !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
                runSearch(preserve: false)
            } else {
                window?.performClose(nil)
            }
            return true
        }
        return false
    }

    func runSearch(preserve: Bool) {
        currentToken?.cancel()
        let token = ScanState()
        currentToken = token
        searchGen += 1
        let gen = searchGen
        let text = searchField.stringValue
        let filter = filterString()
        var opts = QueryOptions()
        opts.matchCase = Settings.matchCase
        opts.wholeWord = Settings.matchWholeWord
        opts.matchPath = Settings.matchPath
        opts.regex = Settings.matchRegex
        opts.showHidden = Settings.showHidden
        let sk = sortKey, asc = ascending
        updateTitle()
        Self.searchQueue.async { [weak self] in
            if token.cancelled { return }
            let out = SearchEngine.run(text: text, filter: filter, opts: opts, sort: sk, ascending: asc,
                                       cancelled: { token.cancelled })
            DispatchQueue.main.async {
                guard let self = self, let out = out, !token.cancelled, gen == self.searchGen else { return }
                self.apply(out, preserve: preserve)
            }
        }
    }

    private func apply(_ out: SearchOutput, preserve: Bool) {
        let selMain = table.selectedRowIndexes
        let selOff = offlineTable.selectedRowIndexes
        let originMain = mainScroll.contentView.bounds.origin
        let originOff = offlineScroll.contentView.bounds.origin
        online = out.online
        offline = out.offline
        totalIndexed = out.total
        lastError = out.error
        table.reloadData()
        offlineTable.reloadData()
        if preserve {
            let m = selMain.filter { $0 < online.count }
            table.selectRowIndexes(IndexSet(m), byExtendingSelection: false)
            let o = selOff.filter { $0 < offline.count }
            offlineTable.selectRowIndexes(IndexSet(o), byExtendingSelection: false)
            mainScroll.contentView.scroll(to: originMain)
            offlineScroll.contentView.scroll(to: originOff)
        } else {
            table.deselectAll(nil)
            offlineTable.deselectAll(nil)
            table.scrollRowToVisible(0)
            if offline.count > 0 { offlineTable.scrollRowToVisible(0) }
        }
        updateOfflineHeader()
        updateStatus()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    // MARK: - Offline section

    private func hasOfflineVolumes() -> Bool {
        VolumeManager.shared.snapshots().contains { !$0.online && $0.enabled && $0.hasIndex }
    }

    func updateOfflineHeader() {
        let show = hasOfflineVolumes()
        offlineContainer.isHidden = !show
        let expanded = Settings.offlineExpanded
        disclosure.state = expanded ? .on : .off
        offlineScroll.isHidden = !expanded
        offlineHeightConstraint.constant = expanded ? offlineExpandedHeight : headerHeight
        var title: String
        if offline.count > 0 {
            title = L.f("offline.header", Fmt.number(offline.count))
            var names = [String]()
            var seen = Set<String>()
            for v in offline.vols where !seen.contains(v.name) {
                seen.insert(v.name)
                names.append(v.name)
            }
            if !names.isEmpty {
                let shown = names.prefix(4).joined(separator: ", ")
                title += "   ·   " + shown + (names.count > 4 ? "…" : "")
            }
        } else {
            title = L.s("offline.none")
        }
        offlineTitle.title = title
        offlineTitle.contentTintColor = offline.count > 0 ? .labelColor : .secondaryLabelColor
    }

    @objc func toggleOfflinePanel(_ sender: Any?) {
        Settings.offlineExpanded.toggle()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.allowsImplicitAnimation = true
            updateOfflineHeader()
            window?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    private func dragOffline(_ dy: CGFloat) {
        guard Settings.offlineExpanded, let h = window?.contentView?.bounds.height else { return }
        let maxH = max(headerHeight + 60, h - 200)
        offlineExpandedHeight = min(maxH, max(headerHeight + 50, offlineExpandedHeight + dy))
        offlineHeightConstraint.constant = offlineExpandedHeight
        UserDefaults.standard.set(Double(offlineExpandedHeight), forKey: "offlineHeight")
    }

    // MARK: - Status / title

    func updateStatus() {
        let focusedOffline = window?.firstResponder === offlineTable
        let t: NSTableView = focusedOffline ? offlineTable : table
        let r = focusedOffline ? offline : online
        let sel = t.selectedRowIndexes
        if sel.count > 0 {
            var sum: Int64 = 0
            var n = 0
            for row in sel where row < r.count {
                n += 1
                if n > 20000 { break }
                if !r.isDir(row) { sum += r.size(row) }
            }
            statusLeft.stringValue = L.f("status.selected", Fmt.number(sel.count), Fmt.sizeHuman(sum))
        } else {
            statusLeft.stringValue = L.f("status.objects", Fmt.number(online.count))
        }
        let snaps = VolumeManager.shared.snapshots()
        if let s = snaps.first(where: { $0.scanning }) {
            statusRight.stringValue = L.f("status.indexing", s.name, Fmt.number(s.progress))
        } else if let e = lastError {
            statusRight.stringValue = e
        } else if snaps.isEmpty || !snaps.contains(where: { $0.hasIndex }) {
            statusRight.stringValue = L.s("status.loading")
        } else {
            let n = snaps.filter { $0.enabled && $0.hasIndex }.count
            statusRight.stringValue = L.f("status.indexed", Fmt.number(totalIndexed), Fmt.number(n))
        }
    }

    func updateTitle() {
        let q = searchField.stringValue
        window?.title = q.isEmpty ? L.s("app.name") : "\(q) - \(L.s("app.name"))"
    }

    // MARK: - Table data source / delegate

    private func results(for t: NSTableView) -> ResultSet { t === offlineTable ? offline : online }

    func numberOfRows(in tableView: NSTableView) -> Int { results(for: tableView).count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn else { return nil }
        let r = results(for: tableView)
        guard row < r.count else { return nil }
        let isOff = tableView === offlineTable
        let cell = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? NSTableCellView) ?? makeCell(col.identifier)
        guard let tf = cell.textField else { return cell }
        tf.textColor = isOff ? .secondaryLabelColor : .labelColor
        switch col.identifier.rawValue {
        case "name":
            tf.stringValue = r.name(row)
            cell.imageView?.image = icon(r, row, offline: isOff)
            cell.imageView?.alphaValue = isOff ? 0.5 : 1
        case "path":
            tf.stringValue = r.folder(row)
        case "size":
            tf.stringValue = r.isDir(row) ? "" : Fmt.sizeKB(r.size(row))
        case "date":
            tf.stringValue = Fmt.date(r.mtime(row))
        case "disk":
            tf.stringValue = r.volume(row).name
        default:
            tf.stringValue = ""
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        if syncingSort { return }
        guard let d = tableView.sortDescriptors.first, let key = d.key, let k = SortKey(rawValue: key) else { return }
        setSort(k, ascending: d.ascending)
    }

    func setSort(_ k: SortKey, ascending asc: Bool) {
        sortKey = k
        ascending = asc
        syncingSort = true
        let d = NSSortDescriptor(key: k.rawValue, ascending: asc)
        for t in [table, offlineTable] as [NSTableView] {
            if t.tableColumns.contains(where: { $0.identifier.rawValue == k.rawValue }) {
                t.sortDescriptors = [d]
            }
        }
        syncingSort = false
        runSearch(preserve: false)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        if tableView === offlineTable { return nil }
        let r = results(for: tableView)
        guard row < r.count else { return nil }
        return NSURL(fileURLWithPath: r.fullPath(row))
    }

    // MARK: - Icons

    private func icon(_ r: ResultSet, _ row: Int, offline: Bool) -> NSImage {
        let isDir = r.isDir(row)
        let name = r.name(row)
        let ext = (name as NSString).pathExtension.lowercased()
        var key: String
        if isDir {
            if ext == "app" && !offline { key = "app:" + r.fullPath(row) }
            else if !ext.isEmpty, let t = UTType(filenameExtension: ext), t.conforms(to: .package) { key = "pkg:" + ext }
            else { key = "dir" }
        } else {
            key = "ext:" + ext
        }
        if let img = iconCache[key] { return img }
        let img: NSImage
        if key.hasPrefix("app:") {
            img = NSWorkspace.shared.icon(forFile: r.fullPath(row))
        } else if key == "dir" {
            img = NSWorkspace.shared.icon(for: .folder)
        } else if key.hasPrefix("pkg:") {
            img = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .folder)
        } else {
            img = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
        img.size = NSSize(width: 16, height: 16)
        if iconCache.count > 600 { iconCache.removeAll() }
        iconCache[key] = img
        return img
    }

    // MARK: - Selection helpers

    private var activeTable: ResultsTableView {
        if let fr = window?.firstResponder as? ResultsTableView { return fr }
        return table
    }

    private func selectedRows(_ t: NSTableView) -> [Int] {
        let r = results(for: t)
        var rows = t.selectedRowIndexes.filter { $0 < r.count }
        if rows.isEmpty && t.clickedRow >= 0 && t.clickedRow < r.count { rows = [t.clickedRow] }
        return Array(rows)
    }

    private func tableFrom(_ sender: Any?) -> ResultsTableView {
        if let t = sender as? ResultsTableView { return t }
        if let m = sender as? NSMenuItem, let t = m.representedObject as? ResultsTableView { return t }
        return activeTable
    }

    private func selectedURLs(_ t: NSTableView) -> [URL] {
        let r = results(for: t)
        return selectedRows(t).map { URL(fileURLWithPath: r.fullPath($0)) }
    }

    // MARK: - Actions

    @objc func focusSearch(_ sender: Any?) {
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    func focusSearchSelectAll() {
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    func typeIntoSearch(_ s: String) {
        window?.makeFirstResponder(searchField)
        searchField.stringValue += s
        let len = (searchField.stringValue as NSString).length
        searchField.currentEditor()?.selectedRange = NSRange(location: len, length: 0)
        runSearch(preserve: false)
    }

    @objc func doubleClicked(_ sender: Any?) {
        guard let t = sender as? ResultsTableView, t.clickedRow >= 0 else { return }
        openSelected(t)
    }

    private func showOfflineInfo(_ t: NSTableView) {
        let rows = selectedRows(t)
        guard let row = rows.first else { return }
        let r = results(for: t)
        let v = r.volume(row)
        let a = NSAlert()
        a.alertStyle = .informational
        a.messageText = L.f("offline.notConnected", v.name)
        a.informativeText = L.f("offline.path", r.fullPath(row)) + "\n" +
            L.f("offline.lastSeen", Fmt.dateLong(v.lastSeen)) + "\n\n" + L.s("offline.connectHint")
        a.addButton(withTitle: L.s("ok"))
        a.addButton(withTitle: L.s("menu.copyFullPath"))
        if a.runModal() == .alertSecondButtonReturn {
            copyStrings([r.fullPath(row)])
        }
    }

    @objc func openSelected(_ sender: Any?) {
        let t = tableFrom(sender)
        if t.isOfflineTable { showOfflineInfo(t); return }
        let urls = selectedURLs(t)
        if urls.count > 15 {
            let a = NSAlert()
            a.messageText = "\(urls.count)"
            a.addButton(withTitle: L.s("menu.open"))
            a.addButton(withTitle: L.s("cancel"))
            if a.runModal() != .alertFirstButtonReturn { return }
        }
        for u in urls { NSWorkspace.shared.open(u) }
    }

    @objc func revealSelected(_ sender: Any?) {
        let t = tableFrom(sender)
        if t.isOfflineTable { showOfflineInfo(t); return }
        let urls = selectedURLs(t)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    private func copyStrings(_ s: [String]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s.joined(separator: "\n"), forType: .string)
    }

    @objc func copyFullPath(_ sender: Any?) {
        let t = tableFrom(sender); let r = results(for: t)
        copyStrings(selectedRows(t).map { r.fullPath($0) })
    }

    @objc func copyName(_ sender: Any?) {
        let t = tableFrom(sender); let r = results(for: t)
        copyStrings(selectedRows(t).map { r.name($0) })
    }

    @objc func copyFolder(_ sender: Any?) {
        let t = tableFrom(sender); let r = results(for: t)
        copyStrings(selectedRows(t).map { r.folder($0) })
    }

    @objc func copyFiles(_ sender: Any?) {
        let t = tableFrom(sender)
        if t.isOfflineTable { copyFullPath(t); return }
        let urls = selectedURLs(t)
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let items = urls.map { u -> NSPasteboardItem in
            let it = NSPasteboardItem()
            it.setString(u.absoluteString, forType: .fileURL)
            it.setString(u.path, forType: .string)
            return it
        }
        pb.writeObjects(items)
    }

    @objc func trashSelected(_ sender: Any?) {
        let t = tableFrom(sender)
        if t.isOfflineTable { return }
        let urls = selectedURLs(t)
        guard !urls.isEmpty else { return }
        let a = NSAlert()
        a.messageText = L.f("trash.confirm", Fmt.number(urls.count))
        a.informativeText = urls.prefix(5).map { $0.lastPathComponent }.joined(separator: "\n") + (urls.count > 5 ? "\n…" : "")
        a.addButton(withTitle: L.s("menu.trash"))
        a.addButton(withTitle: L.s("cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.recycle(urls) { _, error in
            if let e = error { DispatchQueue.main.async { NSAlert(error: e).runModal() } }
        }
    }

    @objc func renameSelected(_ sender: Any?) {
        let t = tableFrom(sender)
        if t.isOfflineTable { return }
        let rows = selectedRows(t)
        guard rows.count == 1 else { return }
        let r = results(for: t)
        let path = r.fullPath(rows[0])
        let oldName = (path as NSString).lastPathComponent
        let a = NSAlert()
        a.messageText = L.s("rename.title")
        a.addButton(withTitle: L.s("rename.button"))
        a.addButton(withTitle: L.s("cancel"))
        let f = NSTextField(string: oldName)
        f.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        DispatchQueue.main.async {
            let base = (oldName as NSString).deletingPathExtension as NSString
            f.currentEditor()?.selectedRange = NSRange(location: 0, length: base.length)
        }
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let newName = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard !newName.isEmpty, newName != oldName, !newName.contains("/") else { return }
        let dest = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newName)
        do { try FileManager.default.moveItem(atPath: path, toPath: dest) }
        catch { NSAlert(error: error).runModal() }
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else {
            if activeTable.isOfflineTable { showOfflineInfo(activeTable); return }
            window?.makeFirstResponder(table)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    @objc func refresh(_ sender: Any?) { runSearch(preserve: true) }

    @objc func sortByMenu(_ sender: NSMenuItem) {
        let keys: [SortKey] = [.name, .path, .size, .date, .disk]
        guard sender.tag >= 0 && sender.tag < keys.count else { return }
        setSort(keys[sender.tag], ascending: ascending)
    }

    @objc func sortAscending(_ sender: Any?) { setSort(sortKey, ascending: true) }
    @objc func sortDescending(_ sender: Any?) { setSort(sortKey, ascending: false) }

    @objc func typeFromMenu(_ sender: NSMenuItem) { setType(sender.tag) }

    @objc func exportResults(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.nameFieldStringValue = (searchField.stringValue.isEmpty ? "Aninda" : searchField.stringValue) + ".csv"
        panel.isExtensionHidden = false
        guard let w = window else { return }
        panel.beginSheetModal(for: w) { resp in
            guard resp == .OK, let url = panel.url else { return }
            let csv = url.pathExtension.lowercased() == "csv"
            var out = ""
            func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            if csv { out += "Name,Path,Size,Date Modified,Disk,Online\n" }
            for (rs, isOn) in [(self.online, true), (self.offline, false)] {
                for row in 0..<rs.count {
                    if csv {
                        let size = rs.isDir(row) ? "" : String(rs.size(row))
                        out += [q(rs.name(row)), q(rs.folder(row)), size, q(Fmt.date(rs.mtime(row))), q(rs.volume(row).name), isOn ? "1" : "0"].joined(separator: ",") + "\n"
                    } else {
                        out += rs.fullPath(row) + "\n"
                    }
                }
            }
            do { try out.write(to: url, atomically: true, encoding: .utf8) }
            catch { NSAlert(error: error).runModal() }
        }
    }

    func currentQueryForBookmark() -> String {
        [searchField.stringValue, filterString()].filter { !$0.isEmpty }.joined(separator: " ")
    }

    func applyBookmark(_ q: String) {
        typeIndex = 0; dateIndex = 0; sizeIndex = 0; customDate = ""; customSize = ""; location = .all
        applyLanguage()
        searchField.stringValue = q
        runSearch(preserve: false)
        focusSearchSelectAll()
    }

    // MARK: - Context menu

    func contextMenu(for t: ResultsTableView) -> NSMenu {
        let m = NSMenu()
        func add(_ key: String, _ sel: Selector, _ ke: String = "", _ mods: NSEvent.ModifierFlags = [.command]) {
            let i = NSMenuItem(title: L.s(key), action: sel, keyEquivalent: ke)
            i.keyEquivalentModifierMask = mods
            i.target = self
            i.representedObject = t
            m.addItem(i)
        }
        if t.isOfflineTable {
            add("menu.open", #selector(openSelected(_:)))
            m.addItem(.separator())
            add("menu.copyFullPath", #selector(copyFullPath(_:)))
            add("menu.copyName", #selector(copyName(_:)))
            add("menu.copyFolder", #selector(copyFolder(_:)))
        } else {
            add("menu.open", #selector(openSelected(_:)))
            add("menu.openPath", #selector(revealSelected(_:)))
            add("menu.quickLook", #selector(toggleQuickLook(_:)))
            m.addItem(.separator())
            add("menu.copy", #selector(copyFiles(_:)))
            add("menu.copyFullPath", #selector(copyFullPath(_:)))
            add("menu.copyName", #selector(copyName(_:)))
            add("menu.copyFolder", #selector(copyFolder(_:)))
            m.addItem(.separator())
            add("menu.rename", #selector(renameSelected(_:)))
            add("menu.trash", #selector(trashSelected(_:)))
        }
        return m
    }

    // MARK: - Menu validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let a = item.action
        if a == #selector(sortByMenu(_:)) {
            let keys: [SortKey] = [.name, .path, .size, .date, .disk]
            item.state = (item.tag < keys.count && keys[item.tag] == sortKey) ? .on : .off
            return true
        }
        if a == #selector(sortAscending(_:)) { item.state = ascending ? .on : .off; return true }
        if a == #selector(sortDescending(_:)) { item.state = ascending ? .off : .on; return true }
        if a == #selector(typeFromMenu(_:)) { item.state = item.tag == typeIndex ? .on : .off; return true }
        if a == #selector(toggleOfflinePanel(_:)) { item.state = Settings.offlineExpanded ? .on : .off; return true }
        let t = tableFrom(item)
        let n = selectedRows(t).count
        if a == #selector(renameSelected(_:)) { return n == 1 && !t.isOfflineTable }
        if a == #selector(trashSelected(_:)) { return n > 0 && !t.isOfflineTable }
        if a == #selector(openSelected(_:)) || a == #selector(revealSelected(_:)) || a == #selector(copyFullPath(_:)) ||
            a == #selector(copyName(_:)) || a == #selector(copyFolder(_:)) || a == #selector(copyFiles(_:)) {
            return n > 0
        }
        return true
    }

    // MARK: - Quick Look

    private var quickLookURLs: [URL] {
        Array(selectedURLs(table).prefix(500))
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let u = quickLookURLs
        guard index < u.count else { return nil }
        return u[index] as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown, event.keyCode == 125 || event.keyCode == 126 {
            table.keyDown(with: event)
            return true
        }
        return false
    }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) {
        currentToken?.cancel()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
        onClose?(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        updateStatus()
    }
}
