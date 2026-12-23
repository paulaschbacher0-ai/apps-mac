import AppKit
import ApplicationServices
import ScreenCaptureKit

struct AppWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let size: CGSize
    var image: NSImage?
}

/// Lecture et pilotage des fenêtres des autres apps.
/// Les images demandent l'accord « Enregistrement de l'écran », le choix d'une fenêtre précise « Accessibilité ».
enum Windows {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    private static func function<T>(_ library: String, _ name: String, _: T.Type) -> T? {
        guard let h = dlopen(library, RTLD_NOW), let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    // Sans API publique ; en leur absence on perd seulement en précision.
    private static let windowID = function("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", "_AXUIElementGetWindow",
                                           (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    private static let sky = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let connection = function(sky, "SLSMainConnectionID", (@convention(c) () -> Int32).self)
    private static let spaces = function(sky, "SLSCopySpacesForWindows", (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)

    private static func hasSpace(_ id: CGWindowID) -> Bool {
        guard let connection, let spaces else { return false }
        return CFArrayGetCount(spaces(connection(), 7, [id] as CFArray)?.takeRetainedValue() ?? [] as CFArray) > 0
    }

    private static func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    private static func accessible(_ pid: pid_t) -> [CGWindowID: AXUIElement] {
        guard let windowID, AXIsProcessTrusted() else { return [:] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var out: [CGWindowID: AXUIElement] = [:]
        for w in get(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            var id: CGWindowID = 0
            if windowID(w, &id) == .success { out[id] = w }
        }
        return out
    }

    /// Fenêtres réelles de ces processus. Beaucoup d'apps gardent des fenêtres invisibles : elles sont écartées.
    static func list(_ pids: Set<pid_t>) async -> [SCWindow] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return [] }
        let known = Set(pids.flatMap { accessible($0).keys })
        return content.windows.filter { w in
            guard let pid = w.owningApplication?.processID, pids.contains(pid), w.windowLayer == 0, w.frame.width > 100, w.frame.height > 80 else { return false }
            return w.isOnScreen || known.contains(w.windowID) || (w.title?.isEmpty == false && hasSpace(w.windowID))
        }.sorted { $0.windowID < $1.windowID } // ordre d'ouverture : les vignettes ne changent pas de place
    }

    static func capture(_ w: SCWindow, height: CGFloat) async -> NSImage? {
        let c = SCStreamConfiguration(), scale = min(1, height * 2 / max(1, w.frame.height))
        c.width = max(1, Int(w.frame.width * scale)); c.height = max(1, Int(w.frame.height * scale))
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        guard let i = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) else { return nil }
        return NSImage(cgImage: i, size: .init(width: i.width / 2, height: i.height / 2))
    }

    /// Amène cette fenêtre devant. Faux si elle n'est pas joignable.
    static func focus(_ w: AppWindow) -> Bool {
        guard let e = accessible(w.pid)[w.id] else { return false }
        AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(e, kAXRaiseAction as CFString)
        return AXUIElementSetAttributeValue(AXUIElementCreateApplication(w.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }

    /// Appuie sur le bouton rouge : l'app peut toujours demander d'enregistrer.
    static func close(_ w: AppWindow) -> Bool {
        guard let e = accessible(w.pid)[w.id], let b = get(e, kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success
    }
}
