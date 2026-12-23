import AppKit
import ApplicationServices

/// Masque le Dock d'Apple et garantit son retour. Le Dock n'est jamais arrêté ni modifié en profondeur.
enum AppleDock {
    private static let domain = "com.apple.dock" as CFString
    private static var script: String? { Bundle.main.path(forResource: "retablir", ofType: "sh") }

    static func hide() {
        guard let script else { return }
        let mine = UserDefaults.standard
        if !mine.bool(forKey: "masque") {
            // Mémorise les réglages d'origine avant d'y toucher.
            CFPreferencesAppSynchronize(domain)
            if let v = CFPreferencesCopyAppValue("autohide" as CFString, domain) as? Bool { mine.set(v ? "true" : "false", forKey: "avant-autohide") }
            else { mine.removeObject(forKey: "avant-autohide") }
            if let v = CFPreferencesCopyAppValue("autohide-delay" as CFString, domain) as? NSNumber { mine.set(v.stringValue, forKey: "avant-delay") }
            else { mine.removeObject(forKey: "avant-delay") }
            mine.set(true, forKey: "masque")
            mine.synchronize()
        }
        // Le gardien : un processus à part, qui survit à un plantage de l'app.
        run("/bin/sh", [script, "\(getpid())"], wait: false)
        CFPreferencesSetAppValue("autohide" as CFString, true as CFBoolean, domain)
        CFPreferencesSetAppValue("autohide-delay" as CFString, 1000 as CFNumber, domain)
        CFPreferencesAppSynchronize(domain)
        run("/usr/bin/killall", ["Dock"], wait: true)
    }

    static func restore() { if let script { run("/bin/sh", [script], wait: true) } }

    private static func run(_ path: String, _ args: [String], wait: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        guard (try? p.run()) != nil, wait else { return }
        p.waitUntilExit()
    }

    /// Apps épinglées dans le Dock d'Apple, pour partir de la même liste.
    static func pinned() -> [URL] {
        let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, domain) as? [[String: Any]] ?? []
        return tiles.compactMap {
            let file = ($0["tile-data"] as? [String: Any])?["file-data"] as? [String: Any]
            guard let s = file?["_CFURLString"] as? String else { return nil }
            return URL(string: s)
        }.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Pastilles de notifications, lues dans le Dock d'Apple. Demande l'autorisation Accessibilité.
    static func badges() -> [String: String] {
        guard AXIsProcessTrusted(), let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        func get(_ e: AXUIElement, _ key: String) -> AnyObject? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
        }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        var out: [String: String] = [:]
        for list in get(app, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            for item in get(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard let label = get(item, "AXStatusLabel") as? String, !label.isEmpty, let url = get(item, kAXURLAttribute) as? URL else { continue }
                out[url.standardizedFileURL.path] = label
            }
        }
        return out
    }
}
