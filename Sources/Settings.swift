import Foundation

extension Notification.Name {
    static let indexChanged = Notification.Name("AnindaIndexChanged")
    static let volumesChanged = Notification.Name("AnindaVolumesChanged")
    static let languageChanged = Notification.Name("AnindaLanguageChanged")
    static let settingsChanged = Notification.Name("AnindaSettingsChanged")
}

enum Settings {
    static let d = UserDefaults.standard

    static func registerDefaults() {
        d.register(defaults: [
            "autoIndexNewVolumes": true,
            "indexNetworkVolumes": true,
            "indexRemovable": true,
            "networkRescanMinutes": 60,
            "showHidden": true,
            "hotkeyEnabled": true,
            "statusItemEnabled": true,
            "showFilterBar": true,
            "showStatusBar": true,
            "matchCase": false,
            "matchWholeWord": false,
            "matchPath": false,
            "matchRegex": false,
            "offlineExpanded": true,
            "excludePaths": [String](),
            "excludeNames": [String](),
            "networkShares": [String](),
            "bookmarks": [[String: String]](),
        ])
    }

    static var autoIndexNewVolumes: Bool { get { d.bool(forKey: "autoIndexNewVolumes") } set { d.set(newValue, forKey: "autoIndexNewVolumes") } }
    static var indexNetworkVolumes: Bool { get { d.bool(forKey: "indexNetworkVolumes") } set { d.set(newValue, forKey: "indexNetworkVolumes") } }
    static var indexRemovable: Bool { get { d.bool(forKey: "indexRemovable") } set { d.set(newValue, forKey: "indexRemovable") } }
    static var networkRescanMinutes: Int { get { max(5, d.integer(forKey: "networkRescanMinutes")) } set { d.set(newValue, forKey: "networkRescanMinutes") } }
    static var showHidden: Bool { get { d.bool(forKey: "showHidden") } set { d.set(newValue, forKey: "showHidden") } }
    static var hotkeyEnabled: Bool { get { d.bool(forKey: "hotkeyEnabled") } set { d.set(newValue, forKey: "hotkeyEnabled") } }
    static var statusItemEnabled: Bool { get { d.bool(forKey: "statusItemEnabled") } set { d.set(newValue, forKey: "statusItemEnabled") } }
    static var showFilterBar: Bool { get { d.bool(forKey: "showFilterBar") } set { d.set(newValue, forKey: "showFilterBar") } }
    static var showStatusBar: Bool { get { d.bool(forKey: "showStatusBar") } set { d.set(newValue, forKey: "showStatusBar") } }
    static var matchCase: Bool { get { d.bool(forKey: "matchCase") } set { d.set(newValue, forKey: "matchCase") } }
    static var matchWholeWord: Bool { get { d.bool(forKey: "matchWholeWord") } set { d.set(newValue, forKey: "matchWholeWord") } }
    static var matchPath: Bool { get { d.bool(forKey: "matchPath") } set { d.set(newValue, forKey: "matchPath") } }
    static var matchRegex: Bool { get { d.bool(forKey: "matchRegex") } set { d.set(newValue, forKey: "matchRegex") } }
    static var offlineExpanded: Bool { get { d.bool(forKey: "offlineExpanded") } set { d.set(newValue, forKey: "offlineExpanded") } }
    static var excludePaths: [String] { get { d.stringArray(forKey: "excludePaths") ?? [] } set { d.set(newValue, forKey: "excludePaths") } }
    static var excludeNames: [String] { get { d.stringArray(forKey: "excludeNames") ?? [] } set { d.set(newValue, forKey: "excludeNames") } }
    static var networkShares: [String] { get { d.stringArray(forKey: "networkShares") ?? [] } set { d.set(newValue, forKey: "networkShares") } }

    static var bookmarks: [(name: String, query: String)] {
        get {
            let arr = d.array(forKey: "bookmarks") as? [[String: String]] ?? []
            var out = [(name: String, query: String)]()
            for dict in arr {
                if let n = dict["name"], let q = dict["query"] { out.append((name: n, query: q)) }
            }
            return out
        }
        set {
            d.set(newValue.map { ["name": $0.name, "query": $0.query] }, forKey: "bookmarks")
        }
    }

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Aninda", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
