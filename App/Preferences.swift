import AppKit

/// What a capture keeps.
enum Captures: String { case text, image, both }

enum Preferences {
    /// A test run sets this so that it does not touch the real history.
    static let home = ProcessInfo.processInfo.environment["REQUEUE_HOME"]
    static let board = ProcessInfo.processInfo.environment["REQUEUE_BOARD"]
        .map { NSPasteboard(name: .init($0)) } ?? .general

    static let relay = URL(string: ProcessInfo.processInfo.environment["REQUEUE_RELAY"] ?? "https://relay-production-e6f28351.up.railway.app")!

    static let changed = Notification.Name("RequeuePreferencesChanged")
    static let sizeLimit = 1_000_000_000

    private static let defaults = home == nil ? UserDefaults.standard : UserDefaults(suiteName: "requeue.test")!

    static var folder: URL {
        home.map { URL(filePath: $0) } ?? URL.applicationSupportDirectory.appending(path: "Requeue")
    }

    private static func set(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static func shortcut(_ key: String, _ fallback: Shortcut) -> Shortcut {
        guard let v = defaults.array(forKey: key) as? [Int], v.count == 2 else { return fallback }
        return Shortcut(code: UInt32(v[0]), modifiers: UInt32(v[1]))
    }

    static var openShortcut: Shortcut {
        get { shortcut("openShortcut", .open) }
        set { set([Int(newValue.code), Int(newValue.modifiers)], "openShortcut") }
    }

    static var captureShortcut: Shortcut {
        get { shortcut("captureShortcut", .capture) }
        set { set([Int(newValue.code), Int(newValue.modifiers)], "captureShortcut") }
    }

    static var captures: Captures {
        get { defaults.string(forKey: "captures").flatMap(Captures.init) ?? .text }
        set { set(newValue.rawValue, "captures") }
    }

    /// Off means that a card goes to the pasteboard only.
    static var pastes: Bool {
        get { defaults.object(forKey: "pastes") as? Bool ?? true }
        set { set(newValue, "pastes") }
    }

    static var welcomed: Bool {
        get { defaults.bool(forKey: "welcomed") }
        set { set(newValue, "welcomed") }
    }

    /// The step where the guide continues after a restart.
    static var guideStep: Int {
        get { defaults.integer(forKey: "guideStep") }
        set { set(newValue, "guideStep") }
    }

    /// The email address of the account. It is nil when the person is not signed in.
    static var account: String? {
        get { defaults.string(forKey: "account") }
        set { set(newValue, "account") }
    }

    static var sharesUsage: Bool {
        get { defaults.object(forKey: "sharesUsage") as? Bool ?? true }
        set { set(newValue, "sharesUsage") }
    }

    /// A random name of this installation, for the usage data only.
    static var install: String {
        if let id = defaults.string(forKey: "install") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "install")
        return id
    }

    /// The usage data that a quit left behind.
    static var unsent: Data? {
        get { defaults.data(forKey: "unsent") }
        set { defaults.set(newValue, forKey: "unsent") }
    }

    /// Zero means that items never expire.
    static var keepDays: Int {
        get { defaults.object(forKey: "keepDays") as? Int ?? 30 }
        set { set(newValue, "keepDays") }
    }

    /// Light or dark mode. Nil follows the system.
    static var appearance: NSAppearance.Name? {
        get { defaults.string(forKey: "appearance").map { .init($0) } }
        set {
            set(newValue?.rawValue, "appearance")
            applyAppearance()
        }
    }

    static func applyAppearance() { NSApp.appearance = appearance.flatMap(NSAppearance.init(named:)) }

    static var ignoredApps: [String] {
        get { defaults.stringArray(forKey: "ignoredApps") ?? ["com.apple.keychainaccess", "com.apple.Passwords"] }
        set { set(newValue, "ignoredApps") }
    }
}
