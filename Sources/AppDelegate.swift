import AppKit
import Carbon

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var action: (() -> Void)?

    func register(keyCode: UInt32, modifiers: UInt32) {
        unregister()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            guard let userData = userData else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hk.action?() }
            return noErr
        }, 1, &spec, me, &handler)
        let id = EventHotKeyID(signature: OSType(0x414E4441), id: 1)
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        if let h = handler { RemoveEventHandler(h); handler = nil }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    var windows = [MainWindowController]()
    var statusItem: NSStatusItem?
    let hotKey = HotKey()
    var options: OptionsWindowController?
    let bookmarksMenu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        Fmt.dateFormatter.locale = L.locale
        buildMainMenu()
        VolumeManager.shared.start()
        LocalServer.shared.start()
        newWindow(nil)
        applyStatusItem()
        applyHotKey()
        hotKey.action = { [weak self] in self?.toggleWindow(nil) }
        NotificationCenter.default.addObserver(forName: .languageChanged, object: nil, queue: .main) { [weak self] _ in
            self?.buildMainMenu()
            self?.applyStatusItem()
        }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyStatusItem()
            self?.applyHotKey()
        }
        if !UserDefaults.standard.bool(forKey: "fdaShown") {
            UserDefaults.standard.set(true, forKey: "fdaShown")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.showFullDiskAccessInfo(nil) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        VolumeManager.shared.saveAllSync()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSearchWindow() }
        return true
    }

    // MARK: - Windows

    @objc func newWindow(_ sender: Any?) {
        let c = MainWindowController()
        c.onClose = { [weak self] wc in
            DispatchQueue.main.async { self?.windows.removeAll { $0 === wc } }
        }
        if let last = windows.last?.window {
            c.window?.setFrame(last.frame.offsetBy(dx: 24, dy: -24), display: false)
        } else if !(c.window?.setFrameUsingName("AnindaMainWindow") ?? false) {
            c.window?.center()
        }
        c.window?.setFrameAutosaveName(windows.isEmpty ? "AnindaMainWindow" : "")
        windows.append(c)
        c.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        c.focusSearchSelectAll()
    }

    func showSearchWindow() {
        if let c = windows.last {
            c.showWindow(nil)
            c.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            c.focusSearchSelectAll()
        } else {
            newWindow(nil)
        }
    }

    @objc func toggleWindow(_ sender: Any?) {
        if NSApp.isActive, let w = NSApp.keyWindow, windows.contains(where: { $0.window === w }) {
            NSApp.hide(nil)
        } else {
            showSearchWindow()
        }
    }

    private var keyController: MainWindowController? {
        if let w = NSApp.keyWindow ?? NSApp.mainWindow { return windows.first { $0.window === w } }
        return windows.last
    }

    // MARK: - Status item / hotkey

    func applyStatusItem() {
        if Settings.statusItemEnabled {
            if statusItem == nil {
                statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                statusItem?.button?.image = NSImage(systemSymbolName: "magnifyingglass.circle", accessibilityDescription: "Anında")
            }
            let m = NSMenu()
            m.addItem(withTitle: L.s("menu.showWindow") + "   ⌥Space", action: #selector(toggleWindow(_:)), keyEquivalent: "").target = self
            m.addItem(withTitle: L.s("menu.newWindow"), action: #selector(newWindow(_:)), keyEquivalent: "").target = self
            m.addItem(.separator())
            m.addItem(withTitle: L.s("menu.reindex"), action: #selector(reindexAll(_:)), keyEquivalent: "").target = self
            m.addItem(withTitle: L.s("menu.settings"), action: #selector(showOptions(_:)), keyEquivalent: "").target = self
            m.addItem(.separator())
            m.addItem(withTitle: L.s("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
            statusItem?.menu = m
        } else if let s = statusItem {
            NSStatusBar.system.removeStatusItem(s)
            statusItem = nil
        }
    }

    func applyHotKey() {
        if Settings.hotkeyEnabled {
            hotKey.register(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        } else {
            hotKey.unregister()
        }
    }

    // MARK: - Menu

    private func item(_ key: String, _ sel: Selector?, _ ke: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: L.s(key), action: sel, keyEquivalent: ke)
        i.keyEquivalentModifierMask = mods
        i.target = target
        i.tag = tag
        return i
    }

    func buildMainMenu() {
        let main = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        let app = NSMenu()
        app.addItem(item("menu.about", #selector(showAbout(_:)), target: self))
        app.addItem(.separator())
        app.addItem(item("menu.settings", #selector(showOptions(_:)), ",", target: self))
        app.addItem(.separator())
        app.addItem(item("menu.hide", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("menu.hideOthers", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item("menu.showAll", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("menu.quit", #selector(NSApplication.terminate(_:)), "q"))
        appItem.submenu = app
        main.addItem(appItem)

        // File
        let file = NSMenu(title: L.s("menu.file"))
        file.addItem(item("menu.newWindow", #selector(newWindow(_:)), "n", target: self))
        file.addItem(.separator())
        file.addItem(item("menu.open", #selector(MainWindowController.openSelected(_:)), "o"))
        file.addItem(item("menu.openPath", #selector(MainWindowController.revealSelected(_:)), "\r"))
        file.addItem(.separator())
        file.addItem(item("menu.export", #selector(MainWindowController.exportResults(_:)), "s"))
        file.addItem(.separator())
        file.addItem(item("menu.close", #selector(NSWindow.performClose(_:)), "w"))
        addSub(main, file)

        // Edit
        let edit = NSMenu(title: L.s("menu.edit"))
        edit.addItem(item("menu.undo", Selector(("undo:")), "z"))
        edit.addItem(item("menu.redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("menu.cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("menu.copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("menu.paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("menu.selectAll", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        edit.addItem(item("menu.copyFullPath", #selector(MainWindowController.copyFullPath(_:)), "c", [.command, .option]))
        edit.addItem(item("menu.copyName", #selector(MainWindowController.copyName(_:))))
        edit.addItem(item("menu.copyFolder", #selector(MainWindowController.copyFolder(_:)), "c", [.command, .option, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("menu.rename", #selector(MainWindowController.renameSelected(_:))))
        edit.addItem(item("menu.trash", #selector(MainWindowController.trashSelected(_:)), "\u{8}"))
        addSub(main, edit)

        // View
        let view = NSMenu(title: L.s("menu.view"))
        view.addItem(item("menu.filterBar", #selector(toggleFilterBar(_:)), target: self))
        view.addItem(item("menu.statusBar", #selector(toggleStatusBar(_:)), target: self))
        view.addItem(item("menu.offlinePanel", #selector(MainWindowController.toggleOfflinePanel(_:)), "l"))
        view.addItem(.separator())
        let sortItem = item("menu.sortBy", nil)
        let sort = NSMenu(title: L.s("menu.sortBy"))
        for (k, key) in ["col.name", "col.path", "col.size", "col.date", "col.disk"].enumerated() {
            sort.addItem(item(key, #selector(MainWindowController.sortByMenu(_:)), "\(k + 1)", [.command, .control], tag: k))
        }
        sort.addItem(.separator())
        sort.addItem(item("menu.ascending", #selector(MainWindowController.sortAscending(_:))))
        sort.addItem(item("menu.descending", #selector(MainWindowController.sortDescending(_:))))
        sortItem.submenu = sort
        view.addItem(sortItem)
        view.addItem(.separator())
        view.addItem(item("menu.quickLook", #selector(MainWindowController.toggleQuickLook(_:)), "y"))
        view.addItem(item("menu.refresh", #selector(MainWindowController.refresh(_:)), "r", [.command, .shift]))
        addSub(main, view)

        // Search
        let search = NSMenu(title: L.s("menu.search"))
        search.addItem(item("menu.matchCase", #selector(toggleMatchCase(_:)), "i", target: self))
        search.addItem(item("menu.wholeWord", #selector(toggleWholeWord(_:)), "b", target: self))
        search.addItem(item("menu.matchPath", #selector(toggleMatchPath(_:)), "u", target: self))
        search.addItem(item("menu.regex", #selector(toggleRegex(_:)), "r", target: self))
        search.addItem(.separator())
        search.addItem(item("menu.showHidden", #selector(toggleShowHidden(_:)), ".", [.command, .shift], target: self))
        search.addItem(.separator())
        for (k, def) in MainWindowController.typeDefs.enumerated() {
            search.addItem(item(def.key, #selector(MainWindowController.typeFromMenu(_:)), "\(k + 1)", [.command, .option], tag: k))
        }
        search.addItem(.separator())
        search.addItem(item("menu.syntax", #selector(showSyntax(_:)), target: self))
        addSub(main, search)

        // Bookmarks
        bookmarksMenu.title = L.s("menu.bookmarks")
        bookmarksMenu.delegate = self
        let bmItem = NSMenuItem(title: L.s("menu.bookmarks"), action: nil, keyEquivalent: "")
        bmItem.submenu = bookmarksMenu
        main.addItem(bmItem)
        rebuildBookmarks()

        // Tools
        let tools = NSMenu(title: L.s("menu.tools"))
        tools.addItem(item("menu.settings", #selector(showOptions(_:)), target: self))
        tools.addItem(item("menu.reindex", #selector(reindexAll(_:)), target: self))
        tools.addItem(item("menu.connectShare", #selector(connectShare(_:)), "k", [.command, .shift], target: self))
        tools.addItem(item("menu.fullDisk", #selector(showFullDiskAccessInfo(_:)), target: self))
        tools.addItem(.separator())
        let langItem = item("menu.language", nil)
        let lang = NSMenu(title: L.s("menu.language"))
        let trI = NSMenuItem(title: "Türkçe", action: #selector(setLanguage(_:)), keyEquivalent: "")
        trI.tag = 0; trI.target = self
        let enI = NSMenuItem(title: "English", action: #selector(setLanguage(_:)), keyEquivalent: "")
        enI.tag = 1; enI.target = self
        lang.addItem(trI); lang.addItem(enI)
        langItem.submenu = lang
        tools.addItem(langItem)
        addSub(main, tools)

        // Window
        let win = NSMenu(title: L.s("menu.window"))
        win.addItem(item("menu.minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        win.addItem(item("menu.zoom", #selector(NSWindow.performZoom(_:))))
        addSub(main, win)
        NSApp.windowsMenu = win

        // Help
        let help = NSMenu(title: L.s("menu.help"))
        help.addItem(item("menu.syntax", #selector(showSyntax(_:)), "?", target: self))
        help.addItem(item("menu.about", #selector(showAbout(_:)), target: self))
        addSub(main, help)
        NSApp.helpMenu = help

        NSApp.mainMenu = main
    }

    private func addSub(_ main: NSMenu, _ sub: NSMenu) {
        let i = NSMenuItem(title: sub.title, action: nil, keyEquivalent: "")
        i.submenu = sub
        main.addItem(i)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === bookmarksMenu { rebuildBookmarks() }
    }

    func rebuildBookmarks() {
        bookmarksMenu.removeAllItems()
        bookmarksMenu.addItem(item("menu.addBookmark", #selector(addBookmark(_:)), "d", target: self))
        bookmarksMenu.addItem(item("menu.clearBookmarks", #selector(clearBookmarks(_:)), target: self))
        let bms = Settings.bookmarks
        if !bms.isEmpty { bookmarksMenu.addItem(.separator()) }
        for b in bms {
            let i = NSMenuItem(title: b.name, action: #selector(openBookmark(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = b.query
            i.toolTip = b.query
            bookmarksMenu.addItem(i)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        switch action {
        case #selector(toggleMatchCase(_:)): item.state = Settings.matchCase ? .on : .off
        case #selector(toggleWholeWord(_:)): item.state = Settings.matchWholeWord ? .on : .off
        case #selector(toggleMatchPath(_:)): item.state = Settings.matchPath ? .on : .off
        case #selector(toggleRegex(_:)): item.state = Settings.matchRegex ? .on : .off
        case #selector(toggleShowHidden(_:)): item.state = Settings.showHidden ? .on : .off
        case #selector(toggleFilterBar(_:)): item.state = Settings.showFilterBar ? .on : .off
        case #selector(toggleStatusBar(_:)): item.state = Settings.showStatusBar ? .on : .off
        case #selector(setLanguage(_:)): item.state = (item.tag == 0) == (L.lang == .tr) ? .on : .off
        case #selector(addBookmark(_:)): return keyController != nil
        case #selector(clearBookmarks(_:)): return !Settings.bookmarks.isEmpty
        default: break
        }
        return true
    }

    // MARK: - Actions

    private func changed() { NotificationCenter.default.post(name: .settingsChanged, object: nil) }

    @objc func toggleMatchCase(_ s: Any?) { Settings.matchCase.toggle(); changed() }
    @objc func toggleWholeWord(_ s: Any?) { Settings.matchWholeWord.toggle(); changed() }
    @objc func toggleMatchPath(_ s: Any?) { Settings.matchPath.toggle(); changed() }
    @objc func toggleRegex(_ s: Any?) { Settings.matchRegex.toggle(); changed() }
    @objc func toggleShowHidden(_ s: Any?) { Settings.showHidden.toggle(); changed() }
    @objc func toggleFilterBar(_ s: Any?) { Settings.showFilterBar.toggle(); changed() }
    @objc func toggleStatusBar(_ s: Any?) { Settings.showStatusBar.toggle(); changed() }

    @objc func setLanguage(_ sender: NSMenuItem) {
        L.lang = sender.tag == 0 ? .tr : .en
    }

    @objc func reindexAll(_ s: Any?) { VolumeManager.shared.rescanAll() }

    @objc func showOptions(_ s: Any?) {
        if options == nil { options = OptionsWindowController() }
        options?.showWindow(nil)
        options?.window?.center()
        options?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func connectShare(_ s: Any?) {
        let a = NSAlert()
        a.messageText = L.s("menu.connectShare").replacingOccurrences(of: "…", with: "")
        a.informativeText = L.s("share.prompt")
        a.addButton(withTitle: L.s("share.connect"))
        a.addButton(withTitle: L.s("cancel"))
        let f = NSTextField(string: "smb://")
        f.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        let save = NSButton(checkboxWithTitle: L.s("share.save"), target: nil, action: nil)
        save.state = .on
        let stack = NSStackView(views: [f, save])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: 56)
        a.accessoryView = stack
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let url = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard url.contains("://") else { return }
        if save.state == .on, !Settings.networkShares.contains(url) {
            Settings.networkShares.append(url)
        }
        VolumeManager.shared.mountShare(url, allowUI: true)
    }

    @objc func showFullDiskAccessInfo(_ s: Any?) {
        let a = NSAlert()
        a.messageText = L.s("fda.title")
        a.informativeText = L.s("fda.text")
        a.addButton(withTitle: L.s("fda.open"))
        a.addButton(withTitle: L.s("fda.later"))
        if a.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func showSyntax(_ s: Any?) {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 470), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        w.title = L.s("syntax.title")
        w.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: w.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.string = L.s("syntax.text")
        tv.textContainerInset = NSSize(width: 12, height: 12)
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        w.contentView = scroll
        w.center()
        w.makeKeyAndOrderFront(nil)
        syntaxPanel = w
    }
    private var syntaxPanel: NSPanel?

    @objc func showAbout(_ s: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Anında",
            .credits: NSAttributedString(string: L.s("about.text"), attributes: [.font: NSFont.systemFont(ofSize: 11)]),
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func addBookmark(_ s: Any?) {
        guard let c = keyController else { return }
        let q = c.currentQueryForBookmark()
        let a = NSAlert()
        a.messageText = L.s("bookmark.name")
        a.informativeText = q
        a.addButton(withTitle: L.s("bookmark.add"))
        a.addButton(withTitle: L.s("cancel"))
        let f = NSTextField(string: c.searchField.stringValue.isEmpty ? q : c.searchField.stringValue)
        f.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Settings.bookmarks.append((name: name, query: q))
        rebuildBookmarks()
    }

    @objc func clearBookmarks(_ s: Any?) {
        Settings.bookmarks = []
        rebuildBookmarks()
    }

    @objc func openBookmark(_ sender: NSMenuItem) {
        guard let q = sender.representedObject as? String else { return }
        if keyController == nil { newWindow(nil) }
        keyController?.applyBookmark(q)
    }
}
