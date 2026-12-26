import Foundation

enum Lang: String { case tr, en }

enum L {
    static var lang: Lang {
        get {
            if let s = UserDefaults.standard.string(forKey: "language"), let l = Lang(rawValue: s) { return l }
            let pref = Locale.preferredLanguages.first ?? "en"
            return pref.hasPrefix("tr") ? .tr : .en
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "language")
            Fmt.dateFormatter.locale = locale
            NotificationCenter.default.post(name: .languageChanged, object: nil)
        }
    }

    static var locale: Locale { Locale(identifier: lang == .tr ? "tr_TR" : "en_US") }

    static func s(_ key: String) -> String {
        let table = lang == .tr ? tr : en
        return table[key] ?? en[key] ?? key
    }

    static func f(_ key: String, _ args: String...) -> String {
        var out = s(key)
        for a in args {
            if let r = out.range(of: "%@") { out.replaceSubrange(r, with: a) }
        }
        return out
    }

    static func minutes(_ m: Int) -> String {
        if m < 60 { return lang == .tr ? "\(m) dakika" : "\(m) minutes" }
        let h = m / 60
        if lang == .tr { return "\(h) saat" }
        return h == 1 ? "1 hour" : "\(h) hours"
    }

    static let tr: [String: String] = [
        "app.name": "Anında",
        "menu.about": "Anında Hakkında",
        "menu.settings": "Seçenekler…",
        "menu.hide": "Anında'yı Gizle",
        "menu.hideOthers": "Diğerlerini Gizle",
        "menu.showAll": "Tümünü Göster",
        "menu.quit": "Anında'dan Çık",
        "menu.file": "Dosya",
        "menu.newWindow": "Yeni Arama Penceresi",
        "menu.open": "Aç",
        "menu.openPath": "Konumu Aç (Finder'da Göster)",
        "menu.export": "Dışa Aktar…",
        "menu.close": "Kapat",
        "menu.edit": "Düzen",
        "menu.undo": "Geri Al",
        "menu.redo": "Yinele",
        "menu.cut": "Kes",
        "menu.copy": "Kopyala",
        "menu.paste": "Yapıştır",
        "menu.selectAll": "Tümünü Seç",
        "menu.copyFullPath": "Tam Yolu Kopyala",
        "menu.copyName": "Adı Kopyala",
        "menu.copyFolder": "Klasör Yolunu Kopyala",
        "menu.trash": "Çöp Sepetine Taşı",
        "menu.rename": "Yeniden Adlandır…",
        "menu.view": "Görünüm",
        "menu.filterBar": "Filtre Çubuğu",
        "menu.statusBar": "Durum Çubuğu",
        "menu.offlinePanel": "Çevrimdışı Diskler Bölümünü Aç/Kapat",
        "menu.sortBy": "Sırala",
        "menu.ascending": "Artan",
        "menu.descending": "Azalan",
        "menu.quickLook": "Hızlı Bakış",
        "menu.refresh": "Yenile",
        "menu.search": "Arama",
        "menu.matchCase": "Büyük/Küçük Harf Eşleştir",
        "menu.wholeWord": "Tam Sözcük Eşleştir",
        "menu.matchPath": "Yolu Eşleştir",
        "menu.regex": "Düzenli İfadeleri (Regex) Etkinleştir",
        "menu.showHidden": "Gizli Dosyaları Göster",
        "menu.syntax": "Arama Sözdizimi…",
        "menu.bookmarks": "Yer İmleri",
        "menu.addBookmark": "Yer İmi Ekle…",
        "menu.clearBookmarks": "Yer İmlerini Temizle",
        "menu.tools": "Araçlar",
        "menu.reindex": "Tüm Diskleri Yeniden Dizinle",
        "menu.connectShare": "Ağ Paylaşımına Bağlan…",
        "menu.fullDisk": "Tam Disk Erişimi Ayarları…",
        "menu.language": "Dil / Language",
        "menu.window": "Pencere",
        "menu.minimize": "Küçült",
        "menu.zoom": "Yakınlaştır",
        "menu.help": "Yardım",
        "menu.showWindow": "Arama Penceresini Göster",

        "col.name": "Ad",
        "col.path": "Yol",
        "col.size": "Boyut",
        "col.date": "Değiştirilme Tarihi",
        "col.disk": "Disk",

        "type.all": "Hepsi",
        "type.audio": "Ses",
        "type.compressed": "Sıkıştırılmış",
        "type.document": "Belge",
        "type.executable": "Çalıştırılabilir",
        "type.folder": "Klasör",
        "type.picture": "Resim",
        "type.video": "Video",

        "date.any": "Herhangi bir tarih",
        "date.today": "Bugün",
        "date.yesterday": "Dün",
        "date.thisweek": "Bu hafta",
        "date.thismonth": "Bu ay",
        "date.thisyear": "Bu yıl",
        "date.last7": "Son 7 gün",
        "date.last30": "Son 30 gün",
        "date.last365": "Son 1 yıl",
        "date.custom": "Özel aralık…",

        "size.any": "Herhangi bir boyut",
        "size.empty": "Boş (0 bayt)",
        "size.tiny": "Çok küçük (0–10 KB)",
        "size.small": "Küçük (10–100 KB)",
        "size.medium": "Orta (100 KB–1 MB)",
        "size.large": "Büyük (1–16 MB)",
        "size.huge": "Çok büyük (16–128 MB)",
        "size.gigantic": "Devasa (128 MB üzeri)",
        "size.gb": "1 GB'den büyük",
        "size.custom": "Özel…",

        "loc.all": "Tüm konumlar",
        "loc.onlineOnly": "Yalnızca bağlı diskler",
        "loc.offlineOnly": "Yalnızca çevrimdışı diskler",
        "loc.folder": "Klasör seç…",

        "filter.type": "Tür:",
        "filter.date": "Tarih:",
        "filter.size": "Boyut:",
        "filter.location": "Konum:",
        "filter.clear": "Filtreleri Temizle",

        "search.placeholder": "Ara",
        "status.objects": "%@ nesne",
        "status.selected": "%@ nesne seçili, %@",
        "status.indexing": "Dizinleniyor: %@ (%@ nesne)…",
        "status.indexed": "Dizin: %@ nesne · %@ disk",
        "status.loading": "Dizin yükleniyor…",

        "offline.header": "Çevrimdışı disklerde: %@ sonuç",
        "offline.none": "Çevrimdışı disklerde sonuç yok",
        "offline.notConnected": "Bu dosya şu anda bağlı olmayan \"%@\" diskinde.",
        "offline.lastSeen": "Diskin son görülmesi: %@",
        "offline.path": "Konum: %@",
        "offline.connectHint": "Dosyayı açmak için diski bağlayın.",

        "ok": "Tamam",
        "cancel": "Vazgeç",
        "from": "Başlangıç:",
        "to": "Bitiş:",
        "min": "En az (ör. 100mb):",
        "max": "En çok (ör. 2gb):",
        "rename.title": "Yeni ad:",
        "rename.button": "Yeniden Adlandır",
        "trash.confirm": "%@ öğe Çöp Sepetine taşınsın mı?",
        "bookmark.name": "Yer imi adı:",
        "bookmark.add": "Ekle",
        "err.regex": "Geçersiz düzenli ifade:",
        "err.generic": "İşlem başarısız oldu",
        "share.prompt": "Ağ paylaşımı adresi (ör. smb://nas.local/Video):",
        "share.connect": "Bağlan",
        "share.save": "Bu paylaşımı kaydet ve açılışta otomatik bağla",

        "fda.title": "Tam Disk Erişimi",
        "fda.text": "Anında'nın tüm dosyalarınızı (Masaüstü, Belgeler, İndirilenler, harici ve ağ diskleri dahil) dizinleyebilmesi için Sistem Ayarları › Gizlilik ve Güvenlik › Tam Disk Erişimi bölümünden Anında'ya izin verin.\n\nİzin vermezseniz bazı klasörler atlanır ve macOS tek tek onay isteyebilir.",
        "fda.open": "Ayarları Aç",
        "fda.later": "Daha Sonra",
        "about.text": "Everything tarzı anında dosya arama — macOS için.\n\nDahili, harici ve ağ (NAS) disklerinizi dizinler, dizinleri kalıcı olarak kaydeder ve bağlı olmayan disklerdeki dosyaların da yerini gösterir.",

        "opt.title": "Seçenekler",
        "opt.general": "Genel",
        "opt.disks": "Diskler",
        "opt.network": "Ağ / NAS",
        "opt.exclude": "Hariç Tutulanlar",
        "opt.language": "Dil / Language:",
        "opt.hotkey": "⌥ Boşluk (Option + Space) ile arama penceresini aç/kapat",
        "opt.statusItem": "Menü çubuğunda simge göster",
        "opt.autoIndex": "Yeni bağlanan diskleri otomatik dizinle",
        "opt.removable": "Harici / çıkarılabilir diskleri dizinle",
        "opt.networkIndex": "Ağ paylaşımlarını (NAS) dizinle",
        "opt.rescanEvery": "Ağ disklerini yeniden tarama aralığı:",
        "opt.scanNow": "Şimdi Tara",
        "opt.forget": "Unut",
        "opt.scanAll": "Tümünü Tara",
        "opt.col.index": "Dizinle",
        "opt.col.kind": "Tür",
        "opt.col.status": "Durum",
        "opt.col.count": "Nesne",
        "opt.col.lastScan": "Son tarama",
        "kind.system": "Sistem diski",
        "kind.internal": "Dahili disk",
        "kind.external": "Harici disk",
        "kind.network": "Ağ (NAS)",
        "state.online": "Bağlı",
        "state.offline": "Çevrimdışı",
        "state.scanning": "Taranıyor… %@",
        "opt.shares.info": "Buraya eklenen paylaşımlara uygulama açılırken otomatik bağlanılmaya çalışılır. Bağlanan her paylaşım (Finder'dan ⌘K ile bağladıklarınız dahil) taranır ve dizini kaydedilir; bağlantı kesilse bile aramada görünmeye devam eder.",
        "opt.add": "Ekle…",
        "opt.remove": "Kaldır",
        "opt.connectNow": "Şimdi Bağlan",
        "opt.exclude.folders": "Bu klasörleri dizinleme:",
        "opt.exclude.names": "Şu adlarla eşleşenleri dizinleme (virgülle ayırın, * ve ? kullanılabilir):",
        "opt.exclude.note": "Değişiklikler bir sonraki taramada uygulanır.",
        "opt.reindexNow": "Şimdi Yeniden Dizinle",
        "forget.confirm": "\"%@\" diskinin kayıtlı dizini silinsin mi?",
        "syntax.title": "Arama Sözdizimi",
        "syntax.text": """
        boşluk          VE (hepsi eşleşmeli):  rapor 2025
        |               VEYA:  mp4|mov
        !               DEĞİL / hariç tut:  video !önizleme
        "  "            Boşluklu ifade:  "düğün videosu"
        * ?             Joker karakter (tüm adla eşleşir):  *.mp4   IMG_????.jpg

        ext:mp4;mov             Uzantı (uzantı: da olur)
        size:>1gb   size:10mb..500mb   size:<100kb   size:empty
        dm:today  dm:yesterday  dm:thisweek  dm:thismonth  dm:last7days
        dm:01.11.2026   dm:>=01.01.2026   dm:01.11.2026..15.11.2026
        (Türkçe: tarih:bugün  tarih:dün  tarih:buhafta  tarih:son7gün  boyut:>1gb)
        file:  folder:          Yalnızca dosya / yalnızca klasör (dosya: klasör:)
        path:proje              Tam yolda ara (yol:)
        infolder:~/Projeler     Bu klasör ve alt klasörlerinde (konum:)
        parent:~/Desktop        Yalnızca doğrudan bu klasörde (üst:)
        disk:"Harici SSD"       Belirli bir diskte (disk:=Ad tam eşleşme)
        online:  offline:       Bağlı / çevrimdışı disklerde
        case:  ww:  regex:      Büyük-küçük harf, tam sözcük, düzenli ifade

        Örnekler:
          düğün ext:mp4;mov size:>500mb dm:thisyear
          *.prproj !yedek infolder:~/Movies
          logo ext:png|ext:svg disk:NAS
        """,
    ]

    static let en: [String: String] = [
        "app.name": "Anında",
        "menu.about": "About Anında",
        "menu.settings": "Options…",
        "menu.hide": "Hide Anında",
        "menu.hideOthers": "Hide Others",
        "menu.showAll": "Show All",
        "menu.quit": "Quit Anında",
        "menu.file": "File",
        "menu.newWindow": "New Search Window",
        "menu.open": "Open",
        "menu.openPath": "Open Path (Show in Finder)",
        "menu.export": "Export…",
        "menu.close": "Close",
        "menu.edit": "Edit",
        "menu.undo": "Undo",
        "menu.redo": "Redo",
        "menu.cut": "Cut",
        "menu.copy": "Copy",
        "menu.paste": "Paste",
        "menu.selectAll": "Select All",
        "menu.copyFullPath": "Copy Full Path",
        "menu.copyName": "Copy Name",
        "menu.copyFolder": "Copy Folder Path",
        "menu.trash": "Move to Trash",
        "menu.rename": "Rename…",
        "menu.view": "View",
        "menu.filterBar": "Filter Bar",
        "menu.statusBar": "Status Bar",
        "menu.offlinePanel": "Toggle Offline Disks Section",
        "menu.sortBy": "Sort By",
        "menu.ascending": "Ascending",
        "menu.descending": "Descending",
        "menu.quickLook": "Quick Look",
        "menu.refresh": "Refresh",
        "menu.search": "Search",
        "menu.matchCase": "Match Case",
        "menu.wholeWord": "Match Whole Word",
        "menu.matchPath": "Match Path",
        "menu.regex": "Enable Regex",
        "menu.showHidden": "Show Hidden Files",
        "menu.syntax": "Search Syntax…",
        "menu.bookmarks": "Bookmarks",
        "menu.addBookmark": "Add to Bookmarks…",
        "menu.clearBookmarks": "Clear Bookmarks",
        "menu.tools": "Tools",
        "menu.reindex": "Reindex All Disks",
        "menu.connectShare": "Connect to Network Share…",
        "menu.fullDisk": "Full Disk Access Settings…",
        "menu.language": "Dil / Language",
        "menu.window": "Window",
        "menu.minimize": "Minimize",
        "menu.zoom": "Zoom",
        "menu.help": "Help",
        "menu.showWindow": "Show Search Window",

        "col.name": "Name",
        "col.path": "Path",
        "col.size": "Size",
        "col.date": "Date Modified",
        "col.disk": "Disk",

        "type.all": "Everything",
        "type.audio": "Audio",
        "type.compressed": "Compressed",
        "type.document": "Document",
        "type.executable": "Executable",
        "type.folder": "Folder",
        "type.picture": "Picture",
        "type.video": "Video",

        "date.any": "Any date",
        "date.today": "Today",
        "date.yesterday": "Yesterday",
        "date.thisweek": "This week",
        "date.thismonth": "This month",
        "date.thisyear": "This year",
        "date.last7": "Last 7 days",
        "date.last30": "Last 30 days",
        "date.last365": "Last year",
        "date.custom": "Custom range…",

        "size.any": "Any size",
        "size.empty": "Empty (0 bytes)",
        "size.tiny": "Tiny (0–10 KB)",
        "size.small": "Small (10–100 KB)",
        "size.medium": "Medium (100 KB–1 MB)",
        "size.large": "Large (1–16 MB)",
        "size.huge": "Huge (16–128 MB)",
        "size.gigantic": "Gigantic (over 128 MB)",
        "size.gb": "Larger than 1 GB",
        "size.custom": "Custom…",

        "loc.all": "All locations",
        "loc.onlineOnly": "Connected disks only",
        "loc.offlineOnly": "Offline disks only",
        "loc.folder": "Choose folder…",

        "filter.type": "Type:",
        "filter.date": "Date:",
        "filter.size": "Size:",
        "filter.location": "Location:",
        "filter.clear": "Clear Filters",

        "search.placeholder": "Search",
        "status.objects": "%@ objects",
        "status.selected": "%@ objects selected, %@",
        "status.indexing": "Indexing: %@ (%@ objects)…",
        "status.indexed": "Index: %@ objects · %@ disks",
        "status.loading": "Loading index…",

        "offline.header": "On offline disks: %@ results",
        "offline.none": "No results on offline disks",
        "offline.notConnected": "This file is on \"%@\", which is not connected right now.",
        "offline.lastSeen": "Disk last seen: %@",
        "offline.path": "Location: %@",
        "offline.connectHint": "Connect the disk to open the file.",

        "ok": "OK",
        "cancel": "Cancel",
        "from": "From:",
        "to": "To:",
        "min": "Minimum (e.g. 100mb):",
        "max": "Maximum (e.g. 2gb):",
        "rename.title": "New name:",
        "rename.button": "Rename",
        "trash.confirm": "Move %@ items to the Trash?",
        "bookmark.name": "Bookmark name:",
        "bookmark.add": "Add",
        "err.regex": "Invalid regular expression:",
        "err.generic": "The operation failed",
        "share.prompt": "Network share address (e.g. smb://nas.local/Video):",
        "share.connect": "Connect",
        "share.save": "Save this share and reconnect at launch",

        "fda.title": "Full Disk Access",
        "fda.text": "To let Anında index all your files (including Desktop, Documents, Downloads, external and network disks), allow it in System Settings › Privacy & Security › Full Disk Access.\n\nWithout it some folders are skipped and macOS may ask for permission folder by folder.",
        "fda.open": "Open Settings",
        "fda.later": "Later",
        "about.text": "Everything-style instant file search for macOS.\n\nIndexes your internal, external and network (NAS) disks, keeps the indexes on disk, and shows where files are even when their disk isn't connected.",

        "opt.title": "Options",
        "opt.general": "General",
        "opt.disks": "Disks",
        "opt.network": "Network / NAS",
        "opt.exclude": "Exclude",
        "opt.language": "Dil / Language:",
        "opt.hotkey": "Toggle the search window with ⌥ Space (Option + Space)",
        "opt.statusItem": "Show icon in the menu bar",
        "opt.autoIndex": "Automatically index newly connected disks",
        "opt.removable": "Index external / removable disks",
        "opt.networkIndex": "Index network shares (NAS)",
        "opt.rescanEvery": "Rescan network disks every:",
        "opt.scanNow": "Scan Now",
        "opt.forget": "Forget",
        "opt.scanAll": "Scan All",
        "opt.col.index": "Index",
        "opt.col.kind": "Type",
        "opt.col.status": "Status",
        "opt.col.count": "Objects",
        "opt.col.lastScan": "Last scan",
        "kind.system": "System disk",
        "kind.internal": "Internal disk",
        "kind.external": "External disk",
        "kind.network": "Network (NAS)",
        "state.online": "Connected",
        "state.offline": "Offline",
        "state.scanning": "Scanning… %@",
        "opt.shares.info": "Shares added here are reconnected automatically when the app starts. Every connected share (including ones you mount in Finder with ⌘K) is scanned and its index is saved, so its files stay searchable after it disconnects.",
        "opt.add": "Add…",
        "opt.remove": "Remove",
        "opt.connectNow": "Connect Now",
        "opt.exclude.folders": "Don't index these folders:",
        "opt.exclude.names": "Don't index names matching (comma separated, * and ? allowed):",
        "opt.exclude.note": "Changes apply on the next scan.",
        "opt.reindexNow": "Reindex Now",
        "forget.confirm": "Delete the saved index of \"%@\"?",
        "syntax.title": "Search Syntax",
        "syntax.text": """
        space           AND (all must match):  report 2025
        |               OR:  mp4|mov
        !               NOT / exclude:  video !preview
        "  "            Phrase with spaces:  "wedding video"
        * ?             Wildcards (match the whole name):  *.mp4   IMG_????.jpg

        ext:mp4;mov             Extension
        size:>1gb   size:10mb..500mb   size:<100kb   size:empty
        dm:today  dm:yesterday  dm:thisweek  dm:thismonth  dm:last7days
        dm:01.11.2026   dm:>=01.01.2026   dm:01.11.2026..15.11.2026
        file:  folder:          Files only / folders only
        path:project            Match against the full path
        infolder:~/Projects     In this folder and its subfolders
        parent:~/Desktop        Directly in this folder only
        disk:"External SSD"     On a specific disk (disk:=Name for exact)
        online:  offline:       On connected / offline disks
        case:  ww:  regex:      Match case, whole word, regular expression

        Examples:
          wedding ext:mp4;mov size:>500mb dm:thisyear
          *.prproj !backup infolder:~/Movies
          logo ext:png|ext:svg disk:NAS
        """,
    ]
}
